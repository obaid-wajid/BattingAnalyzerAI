
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:video_player/video_player.dart';

/// Average of the three 1–5 batting scores.
int battingScore(int stance, int stroke, int posture) {
  return ((stance + stroke + posture) / 3).round();
}

class AnalysisScreen extends StatefulWidget {
  const AnalysisScreen({
    super.key,
    required this.userId,
    required this.videoId,
    required this.videoUrl,
    required this.fileName,
    this.initial,
  });

  final String userId;
  final String videoId;
  final String videoUrl;
  final String fileName;
  final Map<String, dynamic>? initial;

  @override
  State<AnalysisScreen> createState() => _AnalysisScreenState();
}

class _AnalysisScreenState extends State<AnalysisScreen> {
  // Change this IP if your PC's Wi-Fi IP changes.
  static const String apiBaseUrl = 'http://192.168.100.7:8000';

  late final TextEditingController _notesController;

  late double _stance;
  late double _stroke;
  late double _posture;

  VideoPlayerController? _controller;

  bool _saving = false;
  bool _analyzing = false;

  String? _playerError;
  String? _aiError;

  Map<String, dynamic>? _aiAnalysis;

  @override
  void initState() {
    super.initState();

    final initial = widget.initial;

    _stance = (initial?['stance'] as num?)?.toDouble() ?? 3;
    _stroke = (initial?['stroke'] as num?)?.toDouble() ?? 3;
    _posture = (initial?['posture'] as num?)?.toDouble() ?? 3;

    _notesController = TextEditingController(
      text: initial?['notes'] as String? ?? '',
    );

    _aiAnalysis = initial?['aiAnalysis'] is Map
        ? Map<String, dynamic>.from(initial!['aiAnalysis'] as Map)
        : null;

    _openVideo();
  }

  Future<void> _openVideo() async {
    if (widget.videoUrl.isEmpty) {
      if (!mounted) return;

      setState(() {
        _playerError = 'This session has no video URL yet.';
      });
      return;
    }

    final controller = VideoPlayerController.networkUrl(
      Uri.parse(widget.videoUrl),
    );

    _controller = controller;

    try {
      await controller.initialize();

      if (!mounted) return;

      setState(() {});
    } catch (_) {
      if (!mounted) return;

      setState(() {
        _playerError =
            'Could not play this video. You can still analyze or save it.';
      });
    }
  }

  /// Downloads the Cloudinary video and sends it to FastAPI.
  Future<void> _analyzeVideo() async {
    if (widget.videoUrl.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No video URL is available.'),
        ),
      );
      return;
    }

    setState(() {
      _analyzing = true;
      _aiError = null;
      _aiAnalysis = null;
    });

    try {
      // Step 1: Download video from Cloudinary.
      final videoResponse = await http
          .get(Uri.parse(widget.videoUrl))
          .timeout(const Duration(seconds: 120));

      if (videoResponse.statusCode != 200) {
        throw Exception(
          'Could not download video. HTTP ${videoResponse.statusCode}',
        );
      }

      if (videoResponse.bodyBytes.isEmpty) {
        throw Exception('The downloaded video is empty.');
      }

      // Step 2: Prepare multipart request for FastAPI.
      final request = http.MultipartRequest(
        'POST',
        Uri.parse('$apiBaseUrl/analyze-video'),
      );

      request.files.add(
        http.MultipartFile.fromBytes(
          'file',
          videoResponse.bodyBytes,
          filename: widget.fileName.toLowerCase().endsWith('.mp4')
              ? widget.fileName
              : '${widget.fileName}.mp4',
          contentType: MediaType('video', 'mp4'),
        ),
      );

      // Step 3: Send video to backend.
      final streamedResponse = await request.send().timeout(
        const Duration(seconds: 180),
      );

      final response = await http.Response.fromStream(streamedResponse);

      if (response.statusCode != 200) {
        String message = response.body;

        try {
          final errorData = jsonDecode(response.body);
          if (errorData is Map && errorData['detail'] != null) {
            message = errorData['detail'].toString();
          }
        } catch (_) {
          // Keep the original response body.
        }

        throw Exception(message);
      }

      // Step 4: Decode AI analysis result.
      final decoded = jsonDecode(response.body);

      if (decoded is! Map<String, dynamic>) {
        throw Exception('Invalid response received from AI backend.');
      }

      if (decoded['status'] != 'success') {
        throw Exception('Backend could not complete the analysis.');
      }

      if (!mounted) return;

      setState(() {
        _aiAnalysis = decoded;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('AI movement analysis completed!'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _aiError = e.toString();
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('AI analysis failed: $e'),
          backgroundColor: Colors.redAccent.shade700,
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _analyzing = false;
        });
      }
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);

    final stance = _stance.round();
    final stroke = _stroke.round();
    final posture = _posture.round();

    final Map<String, dynamic> data = {
      'status': 'analyzed',
      'analysis': {
        'stance': stance,
        'stroke': stroke,
        'posture': posture,
        'score': battingScore(stance, stroke, posture),
        'notes': _notesController.text.trim(),
        'analyzedAt': FieldValue.serverTimestamp(),
      },
    };

    // Save AI results separately from the manual review.
    if (_aiAnalysis != null) {
      data['aiAnalysis'] = _aiAnalysis!;
    }

    try {
      await FirebaseFirestore.instance
          .collection('users')
          .doc(widget.userId)
          .collection('videos')
          .doc(widget.videoId)
          .set(data, SetOptions(merge: true));

      if (!mounted) return;

      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;

      setState(() => _saving = false);

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not save the review: $e'),
          backgroundColor: Colors.redAccent.shade700,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Widget _buildAIResults() {
    final analysis = _aiAnalysis;

    if (analysis == null) {
      return const SizedBox.shrink();
    }

    final movement = analysis['movement_analysis'];

    return Container(
      margin: const EdgeInsets.only(top: 20),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF172338),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.greenAccent.withOpacity(0.4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(
                Icons.auto_awesome,
                color: Colors.greenAccent,
              ),
              SizedBox(width: 8),
              Text(
                'AI ANALYSIS RESULTS',
                style: TextStyle(
                  color: Colors.greenAccent,
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          _resultItem(
            'Video duration',
            '${analysis['duration_seconds'] ?? 'N/A'} seconds',
          ),

          _resultItem(
            'Total frames',
            '${analysis['total_frames'] ?? 'N/A'}',
          ),

          _resultItem(
            'Sampled frames',
            '${analysis['sampled_frames'] ?? 'N/A'}',
          ),

          _resultItem(
            'Pose detected',
            '${analysis['pose_detected_frames'] ?? 'N/A'}',
          ),

          const SizedBox(height: 12),

          const Text(
            'Movement analysis',
            style: TextStyle(
              color: Colors.greenAccent,
              fontWeight: FontWeight.bold,
              fontSize: 15,
            ),
          ),

          const SizedBox(height: 8),

          if (movement is Map)
            Text(
              const JsonEncoder.withIndent('  ').convert(movement),
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 12,
                height: 1.5,
              ),
            )
          else
            const Text(
              'No movement details available.',
              style: TextStyle(color: Colors.white70),
            ),

          const SizedBox(height: 12),

          Text(
            'Backend message: ${analysis['message'] ?? 'Analysis completed'}',
            style: const TextStyle(
              color: Colors.white54,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _resultItem(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: const TextStyle(color: Colors.white70),
          ),
          Text(
            value,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  @override
  void dispose() {
    _notesController.dispose();
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final score = battingScore(
      _stance.round(),
      _stroke.round(),
      _posture.round(),
    );

    final controller = _controller;
    final ready = controller != null && controller.value.isInitialized;

    return Scaffold(
      backgroundColor: const Color(0xFF0A0F1D),

      appBar: AppBar(
        backgroundColor: const Color(0xFF0F172A),
        foregroundColor: Colors.white,
        title: const Text('Batting review'),
      ),

      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              widget.fileName,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),

            const SizedBox(height: 8),

            const Text(
              'Watch your batting video and analyze your movement using AI. You can also add your own review.',
              style: TextStyle(
                color: Colors.white70,
                height: 1.4,
              ),
            ),

            const SizedBox(height: 16),

            if (_playerError != null)
              Text(
                _playerError!,
                style: const TextStyle(color: Colors.amberAccent),
              )
            else if (!ready)
              const SizedBox(
                height: 180,
                child: Center(
                  child: CircularProgressIndicator(
                    color: Colors.greenAccent,
                  ),
                ),
              )
            else
              ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Column(
                  children: [
                    AspectRatio(
                      aspectRatio: controller.value.aspectRatio > 0
                          ? controller.value.aspectRatio
                          : 16 / 9,
                      child: VideoPlayer(controller),
                    ),

                    VideoProgressIndicator(
                      controller,
                      allowScrubbing: true,
                      colors: const VideoProgressColors(
                        playedColor: Colors.greenAccent,
                        bufferedColor: Colors.white24,
                        backgroundColor: Colors.white12,
                      ),
                    ),

                    TextButton.icon(
                      onPressed: () {
                        setState(() {
                          if (controller.value.isPlaying) {
                            controller.pause();
                          } else {
                            controller.play();
                          }
                        });
                      },
                      icon: Icon(
                        controller.value.isPlaying
                            ? Icons.pause
                            : Icons.play_arrow,
                        color: Colors.greenAccent,
                      ),
                      label: Text(
                        controller.value.isPlaying ? 'Pause' : 'Play',
                        style: const TextStyle(
                          color: Colors.greenAccent,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

            const SizedBox(height: 20),

            // AI analysis button.
            ElevatedButton.icon(
              onPressed: _analyzing ? null : _analyzeVideo,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.greenAccent.shade700,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 16),
              ),
              icon: _analyzing
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.auto_awesome),
              label: Text(
                _analyzing ? 'ANALYZING VIDEO...' : 'ANALYZE WITH AI',
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),

            if (_analyzing)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Text(
                  'Please wait. Your video is being processed.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white70),
                ),
              ),

            if (_aiError != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _aiError!,
                  style: const TextStyle(color: Colors.redAccent),
                ),
              ),

            // AI results.
            _buildAIResults(),

            const SizedBox(height: 24),

            const Divider(color: Colors.white24),

            const SizedBox(height: 12),

            const Text(
              'MANUAL BATTING REVIEW',
              style: TextStyle(
                color: Colors.greenAccent,
                fontWeight: FontWeight.bold,
                fontSize: 16,
              ),
            ),

            const SizedBox(height: 12),

            Text(
              'Overall $score / 5',
              style: const TextStyle(
                color: Colors.greenAccent,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
            ),

            _ScoreSlider(
              label: 'Stance',
              value: _stance,
              onChanged: (value) => setState(() => _stance = value),
            ),

            _ScoreSlider(
              label: 'Stroke',
              value: _stroke,
              onChanged: (value) => setState(() => _stroke = value),
            ),

            _ScoreSlider(
              label: 'Posture',
              value: _posture,
              onChanged: (value) => setState(() => _posture = value),
            ),

            const SizedBox(height: 8),

            TextField(
              controller: _notesController,
              maxLines: 4,
              style: const TextStyle(color: Colors.white),
              decoration: const InputDecoration(
                labelText: 'Notes',
                alignLabelWithHint: true,
                labelStyle: TextStyle(color: Colors.white70),
                enabledBorder: OutlineInputBorder(
                  borderSide: BorderSide(color: Colors.white24),
                ),
                focusedBorder: OutlineInputBorder(
                  borderSide: BorderSide(
                    color: Colors.greenAccent,
                  ),
                ),
              ),
            ),

            const SizedBox(height: 20),

            ElevatedButton.icon(
              onPressed: _saving ? null : _save,
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.greenAccent.shade700,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              icon: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.save_outlined),
              label: Text(
                _saving ? 'SAVING...' : 'SAVE REVIEW',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ScoreSlider extends StatelessWidget {
  const _ScoreSlider({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '$label  ${value.round()}/5',
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w600,
            ),
          ),
          Slider(
            value: value,
            min: 1,
            max: 5,
            divisions: 4,
            activeColor: Colors.greenAccent,
            label: '${value.round()}',
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}
