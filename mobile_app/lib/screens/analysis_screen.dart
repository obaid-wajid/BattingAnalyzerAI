import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:video_player/video_player.dart';

import '../analysis_api_response.dart';
import '../analysis_firestore_data.dart';
import '../backend_config.dart';
import '../theme/app_theme.dart';
import '../widgets/sports_ui_widgets.dart';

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
  static const List<_MovementMetricSpec> _movementMetricSpecs = [
    _MovementMetricSpec(
      key: 'shoulder_line_tilt',
      label: 'Shoulder line tilt',
      unit: '°',
      maxScale: 90,
      accentColor: AppColors.cyan,
    ),
    _MovementMetricSpec(
      key: 'hip_line_tilt',
      label: 'Hip line tilt',
      unit: '°',
      maxScale: 90,
      accentColor: AppColors.purple,
    ),
    _MovementMetricSpec(
      key: 'left_knee_angle',
      label: 'Left knee angle',
      unit: '°',
      maxScale: 180,
      accentColor: AppColors.primaryAccent,
    ),
    _MovementMetricSpec(
      key: 'right_knee_angle',
      label: 'Right knee angle',
      unit: '°',
      maxScale: 180,
      accentColor: AppColors.blue,
    ),
    _MovementMetricSpec(
      key: 'head_offset',
      label: 'Head offset',
      unit: '× shoulder width',
      maxScale: 5,
      accentColor: AppColors.orange,
    ),
    _MovementMetricSpec(
      key: 'left_wrist_distance',
      label: 'Left wrist reach',
      unit: '× shoulder width',
      maxScale: 5,
      accentColor: AppColors.cyan,
    ),
    _MovementMetricSpec(
      key: 'right_wrist_distance',
      label: 'Right wrist reach',
      unit: '× shoulder width',
      maxScale: 5,
      accentColor: AppColors.purple,
    ),
  ];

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
        const SnackBar(content: Text('No video URL is available.')),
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
        BackendConfig.endpoint('analyze-video'),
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
      final decoded = AnalysisApiResponse.parseSuccessful(response.body);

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
          backgroundColor: Colors.redAccent,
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

    final data = buildAnalysisSaveData(
      stance: stance,
      stroke: stroke,
      posture: posture,
      score: battingScore(stance, stroke, posture),
      notes: _notesController.text.trim(),
      analyzedAt: FieldValue.serverTimestamp(),
      aiAnalysis: _aiAnalysis,
    );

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

  Map<String, dynamic>? _asStringMap(dynamic value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return Map<String, dynamic>.from(value);
    return null;
  }

  double? _poseDetectionRatio(Map<String, dynamic> analysis) {
    final validation = _asStringMap(analysis['pose_validation']);
    final reportedRatio = validation?['detection_ratio'];
    if (reportedRatio is num) {
      return reportedRatio.toDouble().clamp(0.0, 1.0).toDouble();
    }

    final detectedFrames = analysis['pose_detected_frames'];
    final sampledFrames = analysis['sampled_frames'];
    if (detectedFrames is num && sampledFrames is num && sampledFrames > 0) {
      return (detectedFrames / sampledFrames).clamp(0.0, 1.0).toDouble();
    }

    return null;
  }

  Widget _buildNoAIResultCard() {
    return AppCard(
      padding: const EdgeInsets.all(16),
      borderRadius: 16,
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, color: AppColors.cyan, size: 21),
          SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'AI report not run yet',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                SizedBox(height: 5),
                Text(
                  'Run the video through the analysis backend to view its measured movement data.',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReportStat({
    required String label,
    required String value,
    required Color accent,
    required IconData icon,
  }) {
    return AppCard(
      padding: const EdgeInsets.all(12),
      borderRadius: 15,
      borderColor: accent.withValues(alpha: 0.3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 17, color: accent),
          const SizedBox(height: 9),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: accent,
              fontSize: 17,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 10,
              height: 1.25,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAIResults() {
    final analysis = _aiAnalysis;
    if (analysis == null) return _buildNoAIResultCard();

    final movement = _asStringMap(analysis['movement_analysis']);
    final validation = _asStringMap(analysis['pose_validation']);
    final ratio = _poseDetectionRatio(analysis);
    final detectedFrames = analysis['pose_detected_frames'];
    final sampledFrames = analysis['sampled_frames'];
    final totalFrames = analysis['total_frames'];
    final fps = analysis['fps'];
    final duration = analysis['duration_seconds'];
    final cricketVerified = validation?['cricket_verified'] == true;
    final reportMessage = validation?['message'] ?? analysis['message'];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          title: 'AI Analysis Report',
          subtitle: 'Measured results returned by the analysis backend',
          trailing: StatusPill(
            label: cricketVerified ? 'CRICKET VERIFIED' : 'POSE DATA ONLY',
            color: cricketVerified ? AppColors.secondaryAccent : AppColors.cyan,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        AppCard(
          padding: const EdgeInsets.all(14),
          borderRadius: 15,
          borderColor: AppColors.orange.withValues(alpha: 0.35),
          backgroundColor: AppColors.orange.withValues(alpha: 0.07),
          child: const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.info_outline_rounded,
                color: AppColors.orange,
                size: 19,
              ),
              SizedBox(width: 9),
              Expanded(
                child: Text(
                  'Measured pose and movement data only. Shot recognition and AI coaching are not implemented yet; these approximate measurements are not technique grades.',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        AppCard(
          padding: const EdgeInsets.all(18),
          borderRadius: 20,
          borderColor: AppColors.purple.withValues(alpha: 0.45),
          gradient: LinearGradient(
            colors: [
              AppColors.blue.withValues(alpha: 0.32),
              AppColors.purple.withValues(alpha: 0.28),
              AppColors.surface,
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const StatusPill(
                      label: 'MOVEMENT ANALYSIS',
                      color: AppColors.cyan,
                      icon: Icons.auto_awesome_rounded,
                    ),
                    const SizedBox(height: 13),
                    const Text(
                      'Analysis complete',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      movement?['frames_analyzed'] is num
                          ? '${movement!['frames_analyzed']} frames measured'
                          : 'Backend movement measurements are ready.',
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
              if (ratio != null) ...[
                const SizedBox(width: 12),
                ScoreRingIndicator(
                  progress: ratio,
                  valueText: '${(ratio * 100).round()}%',
                  label: 'POSE DETECTED',
                  size: 90,
                  strokeWidth: 7,
                  accentColor: AppColors.primaryAccent,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Row(
          children: [
            Expanded(
              child: _buildReportStat(
                label: 'VIDEO DURATION',
                value: duration is num
                    ? '${duration.toStringAsFixed(1)}s'
                    : '—',
                accent: AppColors.cyan,
                icon: Icons.timer_outlined,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _buildReportStat(
                label: 'SAMPLED FRAMES',
                value: sampledFrames?.toString() ?? '—',
                accent: AppColors.purple,
                icon: Icons.filter_frames_outlined,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _buildReportStat(
                label: 'POSE FRAMES',
                value: detectedFrames?.toString() ?? '—',
                accent: AppColors.primaryAccent,
                icon: Icons.accessibility_new_rounded,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: [
            Expanded(
              child: _buildReportStat(
                label: 'TOTAL VIDEO FRAMES',
                value: totalFrames?.toString() ?? '—',
                accent: AppColors.blue,
                icon: Icons.movie_filter_outlined,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _buildReportStat(
                label: 'FRAME RATE',
                value: fps is num ? '${fps.toStringAsFixed(1)} fps' : '—',
                accent: AppColors.orange,
                icon: Icons.speed_rounded,
              ),
            ),
          ],
        ),
        if (reportMessage is String && reportMessage.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          AppCard(
            padding: const EdgeInsets.all(14),
            borderRadius: 15,
            backgroundColor: AppColors.surfaceElevated,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.notes_rounded,
                  size: 18,
                  color: AppColors.cyan,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    reportMessage,
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (movement != null) ...[
          const SizedBox(height: AppSpacing.xl),
          _buildMovementSection(movement),
        ],
        const SizedBox(height: AppSpacing.xl),
        _buildTechniqueSection(),
        const SizedBox(height: AppSpacing.xl),
        _buildRecommendationsSection(),
      ],
    );
  }

  Widget _buildMovementSection(Map<String, dynamic> movement) {
    final measurements = _asStringMap(movement['measurements']);
    final cards = <Widget>[];

    if (measurements != null) {
      for (final spec in _movementMetricSpecs) {
        final values = _asStringMap(measurements[spec.key]);
        final average = values?['average'];
        final minimum = values?['minimum'];
        final maximum = values?['maximum'];
        if (average is! num || minimum is! num || maximum is! num) continue;

        cards.add(
          MetricRangeBar(
            label: spec.label,
            average: average.toDouble(),
            minimum: minimum.toDouble(),
            maximum: maximum.toDouble(),
            unit: spec.unit,
            maxScale: spec.maxScale,
            accentColor: spec.accentColor,
          ),
        );
      }
    }

    final footMovement = _buildFootMovementCards(movement['foot_movement']);
    final note = movement['note'];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(
          title: 'Posture & Movement',
          subtitle: 'Approximate 2D pose measurements from this video',
        ),
        const SizedBox(height: AppSpacing.md),
        if (cards.isEmpty)
          const UnavailableFeatureCard(
            title: 'No movement measurements',
            description:
                'The backend did not return summary values for this video.',
            icon: Icons.query_stats_rounded,
          )
        else
          for (final card in cards) ...[
            card,
            const SizedBox(height: AppSpacing.sm),
          ],
        ...footMovement,
        if (note is String && note.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          AppCard(
            padding: const EdgeInsets.all(14),
            borderRadius: 15,
            borderColor: AppColors.orange.withValues(alpha: 0.3),
            backgroundColor: AppColors.orange.withValues(alpha: 0.06),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.info_outline_rounded,
                  size: 18,
                  color: AppColors.orange,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    note,
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 12,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  List<Widget> _buildFootMovementCards(dynamic rawMovement) {
    final movement = _asStringMap(rawMovement);
    if (movement == null) return [];

    final cards = <Widget>[];
    for (final side in const ['left', 'right']) {
      final values = _asStringMap(movement[side]);
      if (values == null) continue;

      final total = values['total_shoulder_widths'];
      final valid = values['valid_segments'];
      final skipped = values['skipped_segments'];
      if (total is! num && valid is! num && skipped is! num) continue;

      cards.add(
        AppCard(
          margin: const EdgeInsets.only(bottom: AppSpacing.sm),
          padding: const EdgeInsets.all(14),
          borderRadius: 15,
          backgroundColor: AppColors.surfaceElevated,
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: AppColors.cyan.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(
                  Icons.directions_walk_rounded,
                  color: AppColors.cyan,
                  size: 19,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${side[0].toUpperCase()}${side.substring(1)} foot movement',
                      style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      [
                        if (valid is num) '${valid.toInt()} valid segments',
                        if (skipped is num) '${skipped.toInt()} skipped',
                      ].join(' • '),
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              if (total is num)
                Text(
                  '${total.toStringAsFixed(2)}×',
                  style: const TextStyle(
                    color: AppColors.cyan,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
            ],
          ),
        ),
      );
    }
    return cards;
  }

  Widget _buildTechniqueSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(
          title: 'Strengths & Areas to Improve',
          subtitle: 'Technique judgments are not returned by this backend',
        ),
        const SizedBox(height: AppSpacing.md),
        const UnavailableFeatureCard(
          title: 'Strengths',
          description: 'No evaluated batting strengths are included in the analysis response.',
          icon: Icons.thumb_up_alt_outlined,
        ),
        const SizedBox(height: AppSpacing.sm),
        const UnavailableFeatureCard(
          title: 'Areas to improve',
          description: 'No technique weaknesses are returned, so this report does not infer corrections from pose estimates.',
          icon: Icons.tune_rounded,
        ),
      ],
    );
  }

  Widget _buildRecommendationsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(
          title: 'Recommendations & Practice',
          subtitle: 'Coaching content based on available analysis data',
        ),
        const SizedBox(height: AppSpacing.md),
        const UnavailableFeatureCard(
          title: 'Recommendations',
          description: 'Personalized batting recommendations are not included in the current backend response.',
          icon: Icons.lightbulb_outline_rounded,
        ),
        const SizedBox(height: AppSpacing.sm),
        const UnavailableFeatureCard(
          title: 'Practice drills',
          description: 'The current backend does not generate training drills or video suggestions.',
          icon: Icons.sports_cricket_rounded,
        ),
      ],
    );
  }

  @override
  void dispose() {
    _notesController.dispose();
    _controller?.dispose();
    super.dispose();
  }

  Widget _buildReportHeader() {
    final reportReady = _aiAnalysis != null;

    return AppCard(
      padding: const EdgeInsets.all(16),
      borderRadius: 18,
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  AppColors.blue.withValues(alpha: 0.3),
                  AppColors.purple.withValues(alpha: 0.3),
                ],
              ),
              borderRadius: BorderRadius.circular(13),
            ),
            child: const Icon(
              Icons.analytics_outlined,
              color: AppColors.cyan,
              size: 23,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'ANALYSIS REPORT',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  widget.fileName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          StatusPill(
            label: reportReady ? 'READY' : 'VIDEO',
            color: reportReady ? AppColors.primaryAccent : AppColors.cyan,
          ),
        ],
      ),
    );
  }

  Widget _buildVideoCard(VideoPlayerController? controller, bool ready) {
    return AppCard(
      padding: const EdgeInsets.all(14),
      borderRadius: 18,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SectionHeader(
            title: 'Session Video',
            subtitle: 'Review the clip before analyzing',
            trailing: StatusPill(
              label: 'PLAYBACK',
              color: AppColors.cyan,
              icon: Icons.play_circle_outline_rounded,
            ),
          ),
          const SizedBox(height: 14),
          if (_playerError != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(15),
              decoration: BoxDecoration(
                color: AppColors.orange.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: AppColors.orange.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.videocam_off_outlined,
                    color: AppColors.orange,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _playerError!,
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else if (!ready || controller == null)
            Container(
              height: 190,
              decoration: BoxDecoration(
                color: AppColors.surfaceElevated,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.border),
              ),
              child: const Center(
                child: CircularProgressIndicator(
                  color: AppColors.cyan,
                  strokeWidth: 2.5,
                ),
              ),
            )
          else
            ClipRRect(
              borderRadius: BorderRadius.circular(14),
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.black,
                  border: Border.all(color: AppColors.border),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Column(
                  children: [
                    AspectRatio(
                      aspectRatio: controller.value.aspectRatio > 0
                          ? controller.value.aspectRatio
                          : 16 / 9,
                      child: VideoPlayer(controller),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: VideoProgressIndicator(
                        controller,
                        allowScrubbing: true,
                        padding: const EdgeInsets.symmetric(vertical: 9),
                        colors: const VideoProgressColors(
                          playedColor: AppColors.primaryAccent,
                          bufferedColor: Colors.white24,
                          backgroundColor: AppColors.border,
                        ),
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
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        color: AppColors.cyan,
                      ),
                      label: Text(
                        controller.value.isPlaying
                            ? 'Pause video'
                            : 'Play video',
                        style: const TextStyle(color: AppColors.cyan),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildManualReview(int score) {
    return AppCard(
      padding: const EdgeInsets.all(18),
      borderRadius: 20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Manual Batting Review',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    SizedBox(height: 4),
                    Text(
                      'Self-ratings for stance, stroke and posture; this score is not AI-generated.',
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              ScoreRingIndicator(
                progress: score / 5,
                valueText: '$score/5',
                label: 'YOUR SCORE',
                size: 82,
                strokeWidth: 7,
                accentColor: AppColors.primaryAccent,
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Divider(),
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
          const SizedBox(height: 10),
          TextField(
            controller: _notesController,
            maxLines: 4,
            style: const TextStyle(color: AppColors.textPrimary),
            decoration: const InputDecoration(
              labelText: 'Review notes',
              hintText: 'Add your observations from this session',
              alignLabelWithHint: true,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          PrimaryActionButton(
            label: 'SAVE REVIEW',
            icon: Icons.save_outlined,
            isLoading: _saving,
            loadingLabel: 'SAVING REVIEW...',
            onPressed: _saving ? null : _save,
          ),
        ],
      ),
    );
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
      backgroundColor: AppColors.background,
      appBar: AppBar(title: const Text('Analysis Report')),
      body: SafeArea(
        child: ListView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.xl,
          ),
          children: [
            _buildReportHeader(),
            const SizedBox(height: AppSpacing.md),
            _buildVideoCard(controller, ready),
            const SizedBox(height: AppSpacing.md),
            PrimaryActionButton(
              label: 'RUN AI MOVEMENT ANALYSIS',
              icon: Icons.auto_awesome_rounded,
              isLoading: _analyzing,
              loadingLabel: 'ANALYZING VIDEO...',
              onPressed: _analyzing ? null : _analyzeVideo,
            ),
            if (_analyzing) ...[
              const SizedBox(height: AppSpacing.sm),
              const AppCard(
                padding: EdgeInsets.all(13),
                child: Row(
                  children: [
                    Icon(
                      Icons.hourglass_top_rounded,
                      color: AppColors.cyan,
                      size: 18,
                    ),
                    SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        'Processing the video with the movement analysis backend.',
                        style: TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (_aiError != null) ...[
              const SizedBox(height: AppSpacing.sm),
              AppCard(
                padding: const EdgeInsets.all(14),
                borderRadius: 15,
                borderColor: AppColors.error.withValues(alpha: 0.4),
                backgroundColor: AppColors.error.withValues(alpha: 0.08),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.error_outline_rounded,
                      color: AppColors.error,
                      size: 19,
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(
                        _aiError!,
                        style: const TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: 12,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.xl),
            _buildAIResults(),
            const SizedBox(height: AppSpacing.xl),
            _buildManualReview(score),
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
              color: AppColors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          Slider(
            value: value,
            min: 1,
            max: 5,
            divisions: 4,
            activeColor: AppColors.cyan,
            inactiveColor: AppColors.border,
            label: '${value.round()}',
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

class _MovementMetricSpec {
  const _MovementMetricSpec({
    required this.key,
    required this.label,
    required this.unit,
    required this.maxScale,
    required this.accentColor,
  });

  final String key;
  final String label;
  final String unit;
  final double maxScale;
  final Color accentColor;
}
