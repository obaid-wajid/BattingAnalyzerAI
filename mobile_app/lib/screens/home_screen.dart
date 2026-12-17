import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:uuid/uuid.dart';
import 'package:video_player/video_player.dart';

import '../analysis_firestore_data.dart';
import '../backend_config.dart';
import '../theme/app_theme.dart';
import '../widgets/sports_ui_widgets.dart';
import 'analysis_screen.dart';

// Custom MultipartRequest to stream bytes and calculate real-time upload progress.
class MultipartRequestWithProgress extends http.MultipartRequest {
  final void Function(int bytes, int totalBytes)? onProgress;

  MultipartRequestWithProgress(super.method, super.url, {this.onProgress});

  @override
  http.ByteStream finalize() {
    final byteStream = super.finalize();
    if (onProgress == null) return byteStream;

    final total = contentLength;
    int bytes = 0;

    final stream = byteStream.transform(
      StreamTransformer.fromHandlers(
        handleData: (List<int> data, EventSink<List<int>> sink) {
          bytes += data.length;
          sink.add(data);
          onProgress!(bytes, total);
        },
      ),
    );

    return http.ByteStream(stream);
  }
}

class _VideoValidationException implements Exception {
  const _VideoValidationException(this.message);

  final String message;
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, this.onOpenRecent, this.onOpenProfile});

  final VoidCallback? onOpenRecent;
  final VoidCallback? onOpenProfile;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final ImagePicker _picker = ImagePicker();

  File? _selectedVideoFile;
  String? _videoFileName;
  Duration? _videoDuration;
  String? _videoFileSize;
  VideoPlayerController? _videoPlayerController;

  bool _isProcessingVideo = false;
  bool _isPlaying = false;
  String? _videoErrorMessage;

  // Cloudinary Upload State
  bool _isUploading = false;
  double _uploadProgress = 0.0;
  bool _isUploaded = false;
  bool _isVideoValidated = false;
  String? _uploadedVideoId;
  String? _uploadedPublicId;
  String? _uploadedSecureUrl;
  http.Client? _activeHttpClient;

  @override
  void dispose() {
    _disposeVideoController();
    _activeHttpClient?.close();
    super.dispose();
  }

  void _disposeVideoController() {
    if (_videoPlayerController != null) {
      _videoPlayerController!.removeListener(_videoListener);
      _videoPlayerController!.dispose();
      _videoPlayerController = null;
    }
  }

  void _videoListener() {
    if (!mounted || _videoPlayerController == null) return;
    final isPlaying = _videoPlayerController!.value.isPlaying;
    if (isPlaying != _isPlaying) {
      setState(() {
        _isPlaying = isPlaying;
      });
    }
  }

  String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  String _formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  Future<void> _validateVideoBeforeUpload(File file, String fileName) async {
    if (!BackendConfig.isConfigured) {
      throw const _VideoValidationException(
        'Backend URL is not configured. Set BACKEND_BASE_URL when running or building the app.',
      );
    }

    final request = http.MultipartRequest(
      'POST',
      BackendConfig.endpoint('validate-video'),
    );
    request.files.add(
      await http.MultipartFile.fromPath('file', file.path, filename: fileName),
    );

    late final http.StreamedResponse response;
    late final String responseBody;
    try {
      response = await request.send().timeout(const Duration(minutes: 3));
      responseBody = await response.stream.bytesToString().timeout(
        const Duration(minutes: 3),
      );
    } on TimeoutException {
      throw const _VideoValidationException(
        'Cricket video validation timed out. Check the backend connection and try again.',
      );
    } on SocketException {
      throw const _VideoValidationException(
        'Could not reach the cricket validation service. Connect to the backend and try again.',
      );
    } on http.ClientException {
      throw const _VideoValidationException(
        'Could not reach the cricket validation service. Connect to the backend and try again.',
      );
    }

    if (response.statusCode != 200) {
      throw _VideoValidationException(
        'Cricket validation failed (HTTP ${response.statusCode}). The video was not uploaded.',
      );
    }

    late final dynamic decoded;
    try {
      decoded = jsonDecode(responseBody);
    } on FormatException {
      throw const _VideoValidationException(
        'The cricket validation service returned an unreadable response. The video was not uploaded.',
      );
    }

    if (decoded is! Map<String, dynamic>) {
      throw const _VideoValidationException(
        'The cricket validation service returned an invalid response. The video was not uploaded.',
      );
    }

    final validation = decoded['validation'];
    if (decoded['status'] == 'accepted' &&
        validation is Map<String, dynamic> &&
        validation['valid'] == true) {
      return;
    }

    final message = decoded['message'];
    throw _VideoValidationException(
      message is String && message.isNotEmpty ? message : 'Cricket batting activity could not be verified. The video was not uploaded.',
    );
  }

  String _displayName(User? user) {
    final name = user?.displayName?.trim();
    if (name != null && name.isNotEmpty) return name;

    final email = user?.email;
    if (email != null && email.contains('@')) {
      return email.substring(0, email.indexOf('@'));
    }

    return 'Player';
  }

  String _formatSessionDate(dynamic value) {
    if (value is Timestamp) {
      final date = value.toDate();
      return '${date.day}/${date.month}/${date.year}';
    }
    return 'Date unavailable';
  }

  Future<void> _pickVideo() async {
    if (_isUploading || _isProcessingVideo) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Wait for the current video operation to finish.'),
        ),
      );
      return;
    }

    VideoPlayerController? tempController;
    try {
      final XFile? pickedFile = await _picker.pickVideo(
        source: ImageSource.gallery,
        maxDuration: const Duration(minutes: 2),
      );

      if (pickedFile == null) return;

      _disposeVideoController();
      setState(() {
        _isProcessingVideo = true;
        _videoErrorMessage = null;
        _selectedVideoFile = null;
        _videoFileName = null;
        _videoDuration = null;
        _videoFileSize = null;
        _isVideoValidated = false;
        _isUploaded = false;
        _uploadProgress = 0.0;
        _uploadedVideoId = null;
        _uploadedPublicId = null;
        _uploadedSecureUrl = null;
      });

      final file = File(pickedFile.path);
      final controller = VideoPlayerController.file(file);
      tempController = controller;

      await controller.initialize();
      final duration = controller.value.duration;

      // Reject if video is longer than 2 minutes (120 seconds)
      if (duration.inSeconds > 120) {
        await controller.dispose();
        tempController = null;
        if (!mounted) return;

        final formattedLength = _formatDuration(duration);
        final errorMsg =
            'Selected video is too long ($formattedLength). Maximum allowed duration is 2:00 minutes.';

        setState(() {
          _isProcessingVideo = false;
          _videoErrorMessage = errorMsg;
        });

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.error_outline, color: Colors.white),
                const SizedBox(width: 10),
                Expanded(child: Text(errorMsg)),
              ],
            ),
            backgroundColor: AppColors.error,
            duration: const Duration(seconds: 4),
          ),
        );
        return;
      }

      try {
        await _validateVideoBeforeUpload(
          file,
          pickedFile.name.isNotEmpty
              ? pickedFile.name
              : file.path.split(Platform.pathSeparator).last,
        );
      } on _VideoValidationException catch (error) {
        await controller.dispose();
        tempController = null;
        if (!mounted) return;

        setState(() {
          _isProcessingVideo = false;
          _videoErrorMessage = error.message;
        });

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(error.message),
            backgroundColor: AppColors.error,
            duration: const Duration(seconds: 5),
          ),
        );
        return;
      }

      // Valid video: clean up previous controller and set new one
      _videoPlayerController = controller;
      tempController = null;
      _videoPlayerController!.addListener(_videoListener);

      String sizeString = '';
      try {
        final bytes = await file.length();
        sizeString = _formatFileSize(bytes);
      } catch (_) {}

      if (!mounted) return;

      setState(() {
        _selectedVideoFile = file;
        _videoFileName = pickedFile.name.isNotEmpty
            ? pickedFile.name
            : file.path.split(Platform.pathSeparator).last;
        _videoDuration = duration;
        _videoFileSize = sizeString;
        _isProcessingVideo = false;
        _videoErrorMessage = null;
        _isPlaying = false;
        _isVideoValidated = true;
        // Reset upload state for newly picked video
        _isUploading = false;
        _uploadProgress = 0.0;
        _isUploaded = false;
        _uploadedVideoId = null;
        _uploadedPublicId = null;
        _uploadedSecureUrl = null;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Row(
            children: [
              Icon(Icons.check_circle_outline, color: AppColors.primaryAccent),
              SizedBox(width: 10),
              Text('Cricket batting video validated and ready!'),
            ],
          ),
          duration: Duration(seconds: 2),
        ),
      );
    } catch (_) {
      await tempController?.dispose();
      if (!mounted) return;
      setState(() {
        _isProcessingVideo = false;
        _videoErrorMessage =
            'Failed to load video. Please select a valid video file.';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_videoErrorMessage!),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  void _removeVideo() {
    if (_isUploading || _isProcessingVideo) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Cannot remove video while it is being processed.'),
        ),
      );
      return;
    }

    _disposeVideoController();
    setState(() {
      _selectedVideoFile = null;
      _videoFileName = null;
      _videoDuration = null;
      _videoFileSize = null;
      _videoErrorMessage = null;
      _isPlaying = false;
      _isUploading = false;
      _uploadProgress = 0.0;
      _isUploaded = false;
      _isVideoValidated = false;
      _uploadedVideoId = null;
      _uploadedPublicId = null;
      _uploadedSecureUrl = null;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Video removed.'),
        duration: Duration(seconds: 1),
      ),
    );
  }

  void _togglePlayPause() {
    if (_videoPlayerController == null ||
        !_videoPlayerController!.value.isInitialized) {
      return;
    }
    setState(() {
      if (_videoPlayerController!.value.isPlaying) {
        _videoPlayerController!.pause();
      } else {
        _videoPlayerController!.play();
      }
    });
  }

  // Cloudinary Unsigned Video Upload with Multipart HTTP
  Future<void> _uploadVideoToCloudinary() async {
    // Prevent duplicate upload taps while an upload is in progress
    if (_isUploading) return;

    if (_isProcessingVideo) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Wait for cricket video validation to finish.'),
        ),
      );
      return;
    }

    if (_selectedVideoFile == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please select a batting video first.'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    if (!_isVideoValidated) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Validate the cricket batting video before uploading.'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    // Prevent unauthenticated users from uploading
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('You must be logged in to upload video.'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    setState(() {
      _isUploading = true;
      _uploadProgress = 0.0;
      _videoErrorMessage = null;
    });

    String? uploadedSecureUrl;
    String? uploadedPublicId;
    double? detectedDuration;

    // STEP A: Upload video file to Cloudinary via unsigned preset
    try {
      const cloudName = 'j6yqqxmw';
      const uploadPreset = 'batting_analyzer';
      final uri = Uri.parse(
        'https://api.cloudinary.com/v1_1/$cloudName/video/upload',
      );

      final client = http.Client();
      _activeHttpClient = client;

      final request = MultipartRequestWithProgress(
        'POST',
        uri,
        onProgress: (bytes, total) {
          if (mounted && total > 0) {
            setState(() {
              _uploadProgress = bytes / total;
            });
          }
        },
      );

      // Unsigned upload preset provided by Cloudinary
      request.fields['upload_preset'] = uploadPreset;
      request.fields['folder'] = 'batting_videos/${user.uid}';

      final fileBytes = await http.MultipartFile.fromPath(
        'file',
        _selectedVideoFile!.path,
      );
      request.files.add(fileBytes);

      final streamedResponse = await client.send(request);
      final responseBody = await streamedResponse.stream.bytesToString();

      if (streamedResponse.statusCode == 200 ||
          streamedResponse.statusCode == 201) {
        final jsonResponse = jsonDecode(responseBody) as Map<String, dynamic>;
        uploadedSecureUrl = jsonResponse['secure_url'] as String?;
        uploadedPublicId = jsonResponse['public_id'] as String?;
        detectedDuration =
            (jsonResponse['duration'] as num?)?.toDouble() ??
            (_videoDuration?.inSeconds.toDouble() ?? 0.0);

        if (uploadedSecureUrl == null || uploadedPublicId == null) {
          throw Exception(
            'Incomplete upload response received from Cloudinary.',
          );
        }
      } else {
        String errorMsg =
            'Cloudinary upload failed (status ${streamedResponse.statusCode})';
        try {
          final errorJson = jsonDecode(responseBody);
          if (errorJson['error']?['message'] != null) {
            errorMsg = errorJson['error']['message'];
          }
        } catch (_) {}
        throw Exception(errorMsg);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isUploading = false;
        _videoErrorMessage = 'Upload error: $e';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_videoErrorMessage!),
          backgroundColor: AppColors.error,
          duration: const Duration(seconds: 5),
        ),
      );
      return;
    } finally {
      _activeHttpClient = null;
    }

    // STEP B: Save Cloudinary metadata to Cloud Firestore
    try {
      const uuid = Uuid();
      final videoId = uuid.v4();
      final durationValue = detectedDuration;

      // Save fields to match Firestore schema & Recent Analyses readers
      await FirebaseFirestore.instance
          .collection('users')
          .doc(user.uid)
          .collection('videos')
          .doc(videoId)
          .set({
            'videoId': videoId,
            'userId': user.uid,
            'filename': _videoFileName ?? 'batting_video.mp4',
            'fileName': _videoFileName ?? 'batting_video.mp4', // compatibility
            'secure_url': uploadedSecureUrl,
            'videoUrl': uploadedSecureUrl, // compatibility
            'public_id': uploadedPublicId,
            'duration': durationValue,
            'uploadedAt': FieldValue.serverTimestamp(),
            'status': 'uploaded',
          });

      if (!mounted) return;

      setState(() {
        _isUploading = false;
        _uploadProgress = 1.0;
        _isUploaded = true;
        _uploadedVideoId = videoId;
        _uploadedPublicId = uploadedPublicId;
        _uploadedSecureUrl = uploadedSecureUrl;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Row(
            children: [
              Icon(Icons.check_circle, color: AppColors.primaryAccent),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Video uploaded to Cloudinary and saved to your profile!',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          duration: Duration(seconds: 4),
        ),
      );
    } catch (e) {
      // Step B Failure: Cloudinary succeeded, BUT Firestore metadata save failed!
      if (!mounted) return;

      final partialError =
          'Video uploaded to Cloudinary, but failed to save session to Firestore: $e';

      setState(() {
        _isUploading = false;
        _videoErrorMessage = partialError;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.warning_amber_rounded, color: AppColors.orange),
                  SizedBox(width: 8),
                  Text(
                    'Cloudinary Succeeded, Firestore Failed',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Video was stored in Cloudinary ($uploadedPublicId), but metadata could not be saved to your Firestore profile: $e',
                style: const TextStyle(fontSize: 12),
              ),
            ],
          ),
          backgroundColor: AppColors.surfaceElevated,
          duration: const Duration(seconds: 7),
        ),
      );
    }
  }

  Future<void> _openReview({
    required String videoId,
    required String videoUrl,
    required String fileName,
    Map<String, dynamic>? initial,
  }) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => AnalysisScreen(
          userId: user.uid,
          videoId: videoId,
          videoUrl: videoUrl,
          fileName: fileName,
          initial: initial,
        ),
      ),
    );

    if (saved == true && mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Batting review saved.')));
    }
  }

  void _openCurrentReview() {
    final videoId = _uploadedVideoId;
    final videoUrl = _uploadedSecureUrl;
    if (videoId == null || videoUrl == null) return;
    _openReview(
      videoId: videoId,
      videoUrl: videoUrl,
      fileName: _videoFileName ?? 'Batting Session',
    );
  }

  Future<void> _handleLogout(BuildContext context) async {
    if (_isUploading) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Upload in Progress'),
          content: const Text(
            'A video is currently uploading to Cloudinary. Logging out will cancel the upload. Do you wish to continue?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.error,
                foregroundColor: Colors.white,
              ),
              child: const Text('Log Out Anyway'),
            ),
          ],
        ),
      );
      if (confirm != true) return;
      _activeHttpClient?.close();
    }

    if (!mounted) return;

    final shouldLogout = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Log Out'),
        content: const Text(
          'Are you sure you want to log out of Batting Analyzer AI?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.error,
              foregroundColor: Colors.white,
            ),
            child: const Text('Log Out'),
          ),
        ],
      ),
    );

    if (shouldLogout == true) {
      _disposeVideoController();
      await FirebaseAuth.instance.signOut();
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    final displayName = _displayName(user);

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        elevation: 0,
        centerTitle: false,
        titleSpacing: AppSpacing.lg,
        title: InkWell(
          onTap: widget.onOpenProfile,
          borderRadius: BorderRadius.circular(24),
          child: Row(
            children: [
              CircleAvatar(
                radius: 19,
                backgroundColor: AppColors.surfaceElevated,
                child: Text(
                  displayName.substring(0, 1).toUpperCase(),
                  style: const TextStyle(
                    color: AppColors.cyan,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'PLAYER DASHBOARD',
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1,
                      ),
                    ),
                    Text(
                      displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: AppSpacing.md),
            child: Material(
              color: AppColors.surface,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _handleLogout(context),
                child: Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppColors.border),
                  ),
                  child: const Icon(
                    Icons.logout_rounded,
                    color: AppColors.textSecondary,
                    size: 20,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.md,
          ),
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _buildUploadPromptCard(),
                  const SizedBox(height: AppSpacing.md),
                  if (_videoErrorMessage != null) ...[
                    AppCard(
                      margin: const EdgeInsets.only(bottom: AppSpacing.md),
                      padding: const EdgeInsets.all(14),
                      borderRadius: 14,
                      backgroundColor: AppColors.error.withValues(alpha: 0.12),
                      borderColor: AppColors.error.withValues(alpha: 0.45),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.warning_amber_rounded,
                            color: AppColors.error,
                            size: 22,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              _videoErrorMessage!,
                              style: const TextStyle(
                                color: AppColors.textPrimary,
                                fontSize: 13,
                                height: 1.35,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (_selectedVideoFile != null) ...[
                    _buildVideoPreviewCard(),
                    const SizedBox(height: AppSpacing.lg),
                  ],
                  _buildRecordingTipsCard(),
                  const SizedBox(height: AppSpacing.lg),
                  _buildRecentAnalysesSection(user?.uid),
                  const SizedBox(height: AppSpacing.lg),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // Upload Batting Video Card
  Widget _buildUploadPromptCard() {
    return AppCard(
      padding: EdgeInsets.zero,
      borderRadius: 22,
      borderColor: AppColors.purple.withValues(alpha: 0.55),
      gradient: LinearGradient(
        colors: [
          AppColors.purple.withValues(alpha: 0.9),
          AppColors.blue.withValues(alpha: 0.82),
          AppColors.surface,
        ],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ),
      child: Stack(
        children: [
          Positioned(
            right: 12,
            top: 16,
            child: Icon(
              Icons.sports_cricket_rounded,
              size: 104,
              color: Colors.white.withValues(alpha: 0.10),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const StatusPill(
                  label: 'AI-POWERED BATTING REVIEW',
                  color: AppColors.primaryAccent,
                  icon: Icons.bolt_rounded,
                ),
                const SizedBox(height: 15),
                const Text(
                  'Your next shot,\nanalyzed',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 25,
                    height: 1.08,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Turn a practice clip into clear batting insights.',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 18),
                ClipRRect(
                  borderRadius: BorderRadius.circular(15),
                  child: CustomPaint(
                    foregroundPainter: _DashedRoundedBorderPainter(
                      color: AppColors.cyan.withValues(alpha: 0.72),
                    ),
                    child: Material(
                      color: AppColors.background.withValues(alpha: 0.28),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(15),
                        onTap:
                            _selectedVideoFile == null &&
                                !_isProcessingVideo &&
                                !_isUploading
                            ? _pickVideo
                            : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 15,
                            vertical: 16,
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 42,
                                height: 42,
                                decoration: BoxDecoration(
                                  color: AppColors.cyan.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: Center(
                                  child: _isProcessingVideo
                                      ? const SizedBox(
                                          width: 20,
                                          height: 20,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: AppColors.cyan,
                                          ),
                                        )
                                      : Icon(
                                          _selectedVideoFile == null
                                              ? Icons.cloud_upload_outlined
                                              : Icons.check_circle_outline,
                                          color: _selectedVideoFile == null
                                              ? AppColors.cyan
                                              : AppColors.primaryAccent,
                                          size: 23,
                                        ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _isProcessingVideo
                                          ? 'Preparing your video'
                                          : _selectedVideoFile == null
                                          ? 'Select a batting video'
                                          : 'Video selected',
                                      style: const TextStyle(
                                        color: AppColors.textPrimary,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      _selectedVideoFile == null
                                          ? 'Tap to browse your gallery'
                                          : 'Preview and manage your clip below',
                                      style: const TextStyle(
                                        color: AppColors.textSecondary,
                                        fontSize: 11,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              if (_selectedVideoFile == null &&
                                  !_isProcessingVideo)
                                const Icon(
                                  Icons.arrow_forward_rounded,
                                  color: AppColors.cyan,
                                  size: 20,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                const StatusPill(
                  label: 'VIDEOS UP TO 2 MINUTES',
                  color: AppColors.orange,
                  icon: Icons.timer_outlined,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRecordingTipsCard() {
    return AppCard(
      padding: const EdgeInsets.all(16),
      borderRadius: 18,
      backgroundColor: AppColors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(
                Icons.lightbulb_outline_rounded,
                color: AppColors.orange,
                size: 20,
              ),
              SizedBox(width: 9),
              Text(
                'Recording Tips',
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _buildRecordingTip(
            Icons.center_focus_strong_outlined,
            'Keep your full body and bat in frame.',
          ),
          const SizedBox(height: 9),
          _buildRecordingTip(
            Icons.stay_current_landscape_rounded,
            'Use a steady, landscape camera angle.',
          ),
          const SizedBox(height: 9),
          _buildRecordingTip(
            Icons.wb_sunny_outlined,
            'Record in clear light at normal speed.',
          ),
        ],
      ),
    );
  }

  Widget _buildRecordingTip(IconData icon, String text) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: AppColors.cyan),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 12,
              height: 1.35,
            ),
          ),
        ),
      ],
    );
  }

  // Playable Video Preview Card with Real-time Cloudinary Upload
  Widget _buildVideoPreviewCard() {
    final controller = _videoPlayerController;
    final isInitialized = controller != null && controller.value.isInitialized;

    final statusColor = _isUploaded
        ? AppColors.primaryAccent
        : (_isUploading ? AppColors.orange : AppColors.cyan);

    return AppCard(
      padding: EdgeInsets.zero,
      borderRadius: 20,
      borderColor: statusColor.withValues(alpha: 0.5),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header inside the card
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.play_circle_fill_rounded,
                    color: statusColor,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'Video Selected',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                StatusPill(
                  label: _isUploaded
                      ? 'UPLOADED'
                      : (_isUploading ? 'UPLOADING' : 'READY'),
                  color: statusColor,
                ),
              ],
            ),
          ),

          // Video Player Screen
          if (isInitialized) ...[
            Container(
              margin: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                color: Colors.black,
                border: Border.all(color: AppColors.border),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  AspectRatio(
                    aspectRatio: controller.value.aspectRatio > 0
                        ? controller.value.aspectRatio
                        : 16 / 9,
                    child: VideoPlayer(controller),
                  ),

                  // Tap Area for Play/Pause
                  Positioned.fill(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _togglePlayPause,
                      child: AnimatedOpacity(
                        opacity: _isPlaying ? 0.0 : 1.0,
                        duration: const Duration(milliseconds: 200),
                        child: Container(
                          color: Colors.black38,
                          child: Center(
                            child: Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Colors.black.withValues(alpha: 0.7),
                                border: Border.all(
                                  color: AppColors.primaryAccent,
                                  width: 2,
                                ),
                              ),
                              child: const Icon(
                                Icons.play_arrow_rounded,
                                size: 44,
                                color: AppColors.primaryAccent,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                  if (_isPlaying)
                    Positioned(
                      top: 10,
                      right: 10,
                      child: GestureDetector(
                        onTap: _togglePlayPause,
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Icon(
                            Icons.pause,
                            size: 18,
                            color: Colors.white70,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),

            // Video Progress Bar
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: VideoProgressIndicator(
                controller,
                allowScrubbing: true,
                padding: const EdgeInsets.symmetric(vertical: 8),
                colors: const VideoProgressColors(
                  playedColor: AppColors.primaryAccent,
                  bufferedColor: Colors.white24,
                  backgroundColor: AppColors.border,
                ),
              ),
            ),
          ] else ...[
            Container(
              height: 180,
              margin: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                color: Colors.black45,
              ),
              child: const Center(
                child: CircularProgressIndicator(color: AppColors.cyan),
              ),
            ),
          ],

          // Video Metadata Section
          Padding(
            padding: const EdgeInsets.all(16),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.surfaceElevated,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.border),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.movie_outlined,
                        color: AppColors.cyan,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _videoFileName ?? 'batting_video.mp4',
                          style: const TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                  const Divider(height: 18),
                  SizedBox(
                    width: double.infinity,
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      spacing: 12,
                      runSpacing: 6,
                      children: [
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.access_time_rounded,
                              size: 16,
                              color: AppColors.orange,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              _videoDuration != null
                                  ? '${_formatDuration(_videoDuration!)} / 02:00'
                                  : '--:--',
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                        if (_videoFileSize != null &&
                            _videoFileSize!.isNotEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.data_usage_rounded,
                                size: 16,
                                color: AppColors.cyan,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                _videoFileSize!,
                                style: const TextStyle(
                                  color: AppColors.textSecondary,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Real-time Upload Progress Bar
          if (_isUploading) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.background,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: AppColors.orange.withValues(alpha: 0.45),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Row(
                            children: [
                              SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: AppColors.orange,
                                ),
                              ),
                              SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  'Uploading to Cloudinary...',
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: AppColors.textPrimary,
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${(_uploadProgress * 100).toInt()}%',
                          style: const TextStyle(
                            color: AppColors.orange,
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: LinearProgressIndicator(
                        value: _uploadProgress,
                        minHeight: 8,
                        backgroundColor: AppColors.border,
                        valueColor: const AlwaysStoppedAnimation<Color>(
                          AppColors.orange,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],

          // Uploaded Confirmation Banner
          if (_isUploaded) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: AppColors.secondaryAccent.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppColors.secondaryAccent.withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.check_circle_rounded,
                      color: AppColors.secondaryAccent,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Uploaded to Cloudinary & Saved in Firestore',
                            style: TextStyle(
                              color: AppColors.textPrimary,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (_uploadedPublicId != null)
                            Text(
                              'Cloudinary ID: $_uploadedPublicId',
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 11,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],

          // Action Buttons: Change Video, Remove
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Expanded(
                  child: SecondaryActionButton(
                    label: 'Change Video',
                    icon: Icons.refresh_rounded,
                    onPressed: _isUploading ? null : _pickVideo,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SecondaryActionButton(
                    label: 'Remove',
                    icon: Icons.delete_outline_rounded,
                    foregroundColor: AppColors.error,
                    borderColor: AppColors.error.withValues(alpha: 0.4),
                    onPressed: _isUploading ? null : _removeVideo,
                  ),
                ),
              ],
            ),
          ),

          const SizedBox(height: 14),

          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
            child: _GradientActionButton(
              label: _isUploading
                  ? 'UPLOADING (${(_uploadProgress * 100).toInt()}%)...'
                  : _isUploaded
                  ? 'ANALYZE VIDEO'
                  : 'UPLOAD VIDEO',
              icon: _isUploaded
                  ? Icons.auto_awesome_rounded
                  : Icons.cloud_upload_rounded,
              isLoading: _isUploading,
              gradientColors: _isUploaded
                  ? const [AppColors.cyan, AppColors.primaryAccent]
                  : const [AppColors.blue, AppColors.cyan],
              foregroundColor: Colors.white,
              onPressed: _isUploading || _isProcessingVideo
                  ? null
                  : _isUploaded
                  ? _openCurrentReview
                  : _uploadVideoToCloudinary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricCard({
    required String label,
    required String value,
    required String detail,
    required IconData icon,
    required Color accent,
  }) {
    return AppCard(
      padding: const EdgeInsets.all(13),
      borderRadius: 16,
      borderColor: accent.withValues(alpha: 0.3),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, color: accent, size: 20),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.55,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 9.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLatestSessionCard(
    QueryDocumentSnapshot<Map<String, dynamic>> document,
  ) {
    final data = document.data();
    final fileName =
        data['filename'] as String? ??
        data['fileName'] as String? ??
        'Batting Session';
    final videoId = data['videoId'] as String? ?? document.id;
    final videoUrl =
        data['secure_url'] as String? ?? data['videoUrl'] as String? ?? '';
    final rawAnalysis = data['analysis'];
    final analysis = rawAnalysis is Map
        ? Map<String, dynamic>.from(rawAnalysis)
        : null;
    final score = analysis?['score'];
    final status = data['status'] as String? ?? 'uploaded';
    final scoreColor = score is num ? AppColors.primaryAccent : AppColors.cyan;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(
          title: 'Latest Session',
          subtitle: 'Continue your batting review',
        ),
        const SizedBox(height: 10),
        AppCard(
          padding: const EdgeInsets.all(14),
          borderRadius: 16,
          borderColor: AppColors.cyan.withValues(alpha: 0.35),
          onTap: videoUrl.isEmpty
              ? null
              : () => _openReview(
                  videoId: videoId,
                  videoUrl: videoUrl,
                  fileName: fileName,
                  initial: analysisInitialFromFirestore(data),
                ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: AppColors.cyan.withValues(alpha: 0.13),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(
                  Icons.play_circle_fill_rounded,
                  color: AppColors.cyan,
                  size: 25,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${_formatSessionDate(data['uploadedAt'])}  •  ${status.toUpperCase()}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              StatusPill(
                label: score is num ? 'SCORE ${score.toInt()}/5' : 'REVIEW',
                color: scoreColor,
              ),
            ],
          ),
        ),
      ],
    );
  }

  // Recent Analyses Section connected to Firestore
  Widget _buildRecentAnalysesSection(String? userId) {
    if (userId == null) {
      return _buildEmptyState();
    }

    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance
          .collection('users')
          .doc(userId)
          .collection('videos')
          .orderBy('uploadedAt', descending: true)
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return AppCard(
            borderColor: AppColors.error.withValues(alpha: 0.45),
            backgroundColor: AppColors.error.withValues(alpha: 0.1),
            child: Text(
              'Could not load sessions: ${snapshot.error}',
              style: const TextStyle(color: AppColors.error),
            ),
          );
        }

        if (snapshot.connectionState == ConnectionState.waiting &&
            !snapshot.hasData) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: CircularProgressIndicator(
                color: AppColors.cyan,
                strokeWidth: 2.5,
              ),
            ),
          );
        }

        final docs = snapshot.data?.docs ?? [];
        final count = docs.length;
        final scores = <double>[];
        for (final document in docs) {
          final analysis = document.data()['analysis'];
          if (analysis is Map && analysis['score'] is num) {
            scores.add((analysis['score'] as num).toDouble());
          }
        }
        final averageScore = scores.isEmpty
            ? null
            : scores.reduce((total, score) => total + score) / scores.length;
        final averagePercent = averageScore == null
            ? null
            : (averageScore * 20).round().clamp(0, 100);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: _buildMetricCard(
                    label: 'SESSIONS',
                    value: '$count',
                    detail: count == 1 ? 'video uploaded' : 'videos uploaded',
                    icon: Icons.video_library_outlined,
                    accent: AppColors.cyan,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _buildMetricCard(
                    label: 'AVG SCORE',
                    value: averagePercent == null ? '—' : '$averagePercent',
                    detail: averagePercent == null
                        ? 'No scored reviews'
                        : 'out of 100',
                    icon: Icons.insights_rounded,
                    accent: AppColors.primaryAccent,
                  ),
                ),
              ],
            ),
            if (docs.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.lg),
              _buildLatestSessionCard(docs.first),
            ],
            const SizedBox(height: AppSpacing.lg),
            SectionHeader(
              title: 'Recent Sessions',
              subtitle: 'Tap any clip to review its batting metrics',
              trailing: StatusPill(
                label: '$count SESSION${count == 1 ? '' : 'S'}',
                color: AppColors.purple,
              ),
            ),
            if (widget.onOpenRecent != null && count > 0) ...[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: widget.onOpenRecent,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.arrow_forward_rounded, size: 16),
                  label: const Text('View all sessions'),
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (count == 0)
              _buildEmptyState()
            else
              Column(
                children: [
                  for (var index = 0; index < docs.length; index++) ...[
                    if (index > 0) const SizedBox(height: 10),
                    Builder(
                      builder: (context) {
                        final data = docs[index].data();
                        final fileName =
                            data['filename'] as String? ??
                            data['fileName'] as String? ??
                            'Batting Session';
                        final durationSec = data['duration'] as num? ?? 0;
                        final status = data['status'] as String? ?? 'uploaded';
                        final publicId = data['public_id'] as String? ?? '';
                        final videoUrl =
                            data['secure_url'] as String? ??
                            data['videoUrl'] as String? ??
                            '';
                        final videoId =
                            data['videoId'] as String? ?? docs[index].id;
                        final analysis = data['analysis'] is Map
                            ? Map<String, dynamic>.from(data['analysis'] as Map)
                            : null;
                        final score = analysis?['score'];
                        final hasScore = score is num;
                        final badgeColor = hasScore
                            ? AppColors.primaryAccent
                            : AppColors.cyan;

                        return AppCard(
                          padding: const EdgeInsets.all(14),
                          borderRadius: 16,
                          onTap: () => _openReview(
                            videoId: videoId,
                            videoUrl: videoUrl,
                            fileName: fileName,
                            initial: analysisInitialFromFirestore(data),
                          ),
                          child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(11),
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    colors: [
                                      badgeColor.withValues(alpha: 0.22),
                                      AppColors.blue.withValues(alpha: 0.14),
                                    ],
                                    begin: Alignment.topLeft,
                                    end: Alignment.bottomRight,
                                  ),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: badgeColor.withValues(alpha: 0.35),
                                  ),
                                ),
                                child: Icon(
                                  Icons.sports_cricket_rounded,
                                  color: badgeColor,
                                  size: 22,
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      fileName,
                                      style: const TextStyle(
                                        color: AppColors.textPrimary,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 14.5,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 5),
                                    Wrap(
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      spacing: 8,
                                      runSpacing: 4,
                                      children: [
                                        Text(
                                          '${durationSec.toInt()}s duration',
                                          style: const TextStyle(
                                            color: AppColors.textSecondary,
                                            fontSize: 12,
                                          ),
                                        ),
                                        StatusPill(
                                          label: hasScore
                                              ? 'SCORE ${score.toInt()}/5'
                                              : status.toUpperCase(),
                                          color: badgeColor,
                                        ),
                                      ],
                                    ),
                                    if (publicId.isNotEmpty) ...[
                                      const SizedBox(height: 4),
                                      Text(
                                        'Cloudinary: $publicId',
                                        style: TextStyle(
                                          color: AppColors.textSecondary
                                              .withValues(alpha: 0.65),
                                          fontSize: 10.5,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Icon(
                                Icons.arrow_forward_ios_rounded,
                                color: badgeColor,
                                size: 16,
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _buildEmptyState() {
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 34),
      borderRadius: 18,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.purple.withValues(alpha: 0.12),
              shape: BoxShape.circle,
              border: Border.all(
                color: AppColors.purple.withValues(alpha: 0.3),
              ),
            ),
            child: const Icon(
              Icons.analytics_outlined,
              size: 40,
              color: AppColors.purple,
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            'No Analyses Yet',
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Upload your batting clip to see AI shot analysis, posture breakdowns, and metrics here.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppColors.textSecondary,
              fontSize: 13,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }
}

class _GradientActionButton extends StatelessWidget {
  const _GradientActionButton({
    required this.label,
    required this.icon,
    required this.gradientColors,
    required this.onPressed,
    this.isLoading = false,
    this.foregroundColor = AppColors.background,
  });

  final String label;
  final IconData icon;
  final List<Color> gradientColors;
  final VoidCallback? onPressed;
  final bool isLoading;
  final Color foregroundColor;

  @override
  Widget build(BuildContext context) {
    final disabled = onPressed == null;

    return SizedBox(
      width: double.infinity,
      height: 52,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: disabled ? AppColors.surfaceElevated : null,
          gradient: disabled
              ? null
              : LinearGradient(
                  colors: gradientColors,
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                ),
        ),
        child: ElevatedButton(
          onPressed: onPressed,
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.transparent,
            shadowColor: Colors.transparent,
            disabledBackgroundColor: Colors.transparent,
            foregroundColor: foregroundColor,
            disabledForegroundColor: AppColors.textSecondary,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isLoading) ...[
                SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: foregroundColor,
                  ),
                ),
                const SizedBox(width: 10),
              ] else ...[
                Icon(icon, size: 20),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.8,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DashedRoundedBorderPainter extends CustomPainter {
  const _DashedRoundedBorderPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const strokeWidth = 1.5;
    final borderRect = Rect.fromLTWH(
      strokeWidth / 2,
      strokeWidth / 2,
      size.width - strokeWidth,
      size.height - strokeWidth,
    );
    final borderPath = Path()
      ..addRRect(
        RRect.fromRectAndRadius(borderRect, const Radius.circular(15)),
      );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;

    for (final metric in borderPath.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final dashEnd = (distance + 7).clamp(0.0, metric.length).toDouble();
        canvas.drawPath(metric.extractPath(distance, dashEnd), paint);
        distance += 12;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedRoundedBorderPainter oldDelegate) {
    return oldDelegate.color != color;
  }
}
