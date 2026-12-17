import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../analysis_firestore_data.dart';
import '../theme/app_theme.dart';
import '../widgets/sports_ui_widgets.dart';
import 'analysis_screen.dart';

class RecentAnalysesScreen extends StatelessWidget {
  const RecentAnalysesScreen({super.key});

  String _formatDate(dynamic value) {
    if (value is Timestamp) {
      final date = value.toDate();
      const months = [
        'Jan',
        'Feb',
        'Mar',
        'Apr',
        'May',
        'Jun',
        'Jul',
        'Aug',
        'Sep',
        'Oct',
        'Nov',
        'Dec',
      ];
      return '${months[date.month - 1]} ${date.day}, ${date.year}';
    }
    return 'Date unavailable';
  }

  String? _formatDuration(dynamic value) {
    if (value is! num || value <= 0) return null;

    final seconds = value.round();
    final minutes = seconds ~/ 60;
    final remainingSeconds = seconds % 60;
    if (minutes == 0) return '${seconds}s';
    return '${minutes}m ${remainingSeconds}s';
  }

  String? _cloudinaryThumbnailUrl(String videoUrl) {
    final uri = Uri.tryParse(videoUrl);
    if (uri == null || !uri.host.endsWith('cloudinary.com')) return null;

    const uploadSegment = '/video/upload/';
    if (!uri.path.contains(uploadSegment)) return null;

    var path = uri.path.replaceFirst(uploadSegment, '${uploadSegment}so_0/');
    final extensionIndex = path.lastIndexOf('.');
    if (extensionIndex > path.lastIndexOf('/')) {
      path = '${path.substring(0, extensionIndex)}.jpg';
    } else {
      path = '$path.jpg';
    }

    return uri.replace(path: path).toString();
  }

  int _scorePercent(num score) => (score * 20).round().clamp(0, 100);

  Color _statusColor(String status) {
    switch (status.toLowerCase()) {
      case 'analyzed':
      case 'complete':
        return AppColors.primaryAccent;
      default:
        return AppColors.cyan;
    }
  }

  Widget _buildThumbnailPlaceholder() {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [AppColors.purple, AppColors.blue, AppColors.surfaceElevated],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(
            Icons.sports_cricket_rounded,
            size: 37,
            color: Colors.white.withValues(alpha: 0.78),
          ),
          Positioned(
            top: 10,
            right: 12,
            child: Container(
              width: 7,
              height: 7,
              decoration: const BoxDecoration(
                color: AppColors.orange,
                shape: BoxShape.circle,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVideoThumbnail(String videoUrl) {
    final thumbnailUrl = _cloudinaryThumbnailUrl(videoUrl);

    return ClipRRect(
      borderRadius: BorderRadius.circular(13),
      child: SizedBox(
        width: 78,
        height: 78,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _buildThumbnailPlaceholder(),
            if (thumbnailUrl != null)
              Image.network(
                thumbnailUrl,
                fit: BoxFit.cover,
                frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
                  return frame == null ? const SizedBox.expand() : child;
                },
                errorBuilder: (context, error, stackTrace) {
                  return const SizedBox.expand();
                },
              ),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Colors.black.withValues(alpha: 0.05),
                    Colors.black.withValues(alpha: 0.45),
                  ],
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                ),
              ),
            ),
            Center(
              child: Container(
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.52),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.72),
                  ),
                ),
                child: const Icon(
                  Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 20,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMessageState({
    required IconData icon,
    required String title,
    required String message,
    Color accent = AppColors.cyan,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: AppCard(
            padding: const EdgeInsets.all(24),
            borderRadius: 22,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 78,
                  height: 78,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                    border: Border.all(color: accent.withValues(alpha: 0.35)),
                  ),
                  child: Icon(icon, size: 36, color: accent),
                ),
                const SizedBox(height: 18),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 13,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: AppCard(
            padding: const EdgeInsets.all(22),
            borderRadius: 22,
            borderColor: AppColors.cyan.withValues(alpha: 0.3),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 116,
                  height: 116,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      colors: [
                        AppColors.cyan.withValues(alpha: 0.18),
                        AppColors.purple.withValues(alpha: 0.2),
                      ],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    border: Border.all(
                      color: AppColors.cyan.withValues(alpha: 0.35),
                    ),
                  ),
                  child: const Icon(
                    Icons.sports_cricket_rounded,
                    size: 60,
                    color: AppColors.cyan,
                  ),
                ),
                const SizedBox(height: 18),
                const StatusPill(
                  label: 'YOUR NEXT SESSION STARTS HERE',
                  color: AppColors.purple,
                  icon: Icons.bolt_rounded,
                ),
                const SizedBox(height: 12),
                const Text(
                  'No sessions yet',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Upload a batting video from the Home tab to see your sessions and analysis here.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 13,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSessionCard({
    required BuildContext context,
    required User user,
    required QueryDocumentSnapshot<Map<String, dynamic>> document,
  }) {
    final video = document.data();
    final videoId = video['videoId'] as String? ?? document.id;
    final videoUrl =
        video['secure_url'] as String? ?? video['videoUrl'] as String? ?? '';
    final fileName =
        video['filename'] as String? ??
        video['fileName'] as String? ??
        'Batting Video';
    final status = video['status'] as String? ?? 'uploaded';
    final analysisData = video['analysis'];
    final analysis = analysisData is Map
        ? Map<String, dynamic>.from(analysisData)
        : null;
    final initial = analysisInitialFromFirestore(video);
    final rawScore = analysis?['score'];
    final score = rawScore is num ? rawScore : null;
    final scoreColor = score == null
        ? _statusColor(status)
        : AppColors.primaryAccent;
    final duration = _formatDuration(video['duration']);

    return AppCard(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.all(13),
      borderRadius: 18,
      borderColor: scoreColor.withValues(alpha: 0.28),
      onTap: videoUrl.isEmpty
          ? null
          : () {
              Navigator.push(
                context,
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
            },
      child: Row(
        children: [
          _buildVideoThumbnail(videoUrl),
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
                const SizedBox(height: 7),
                Wrap(
                  spacing: 9,
                  runSpacing: 5,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _MetadataLabel(
                      icon: Icons.calendar_today_rounded,
                      label: _formatDate(video['uploadedAt']),
                    ),
                    if (duration != null)
                      _MetadataLabel(
                        icon: Icons.schedule_rounded,
                        label: duration,
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                StatusPill(
                  label: status.replaceAll('_', ' ').toUpperCase(),
                  color: scoreColor,
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 48,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (score != null) ...[
                  Text(
                    '${_scorePercent(score)}',
                    style: TextStyle(
                      color: scoreColor,
                      fontSize: 20,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const Text(
                    'SCORE',
                    style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 8,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.7,
                    ),
                  ),
                  const SizedBox(height: 7),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(5),
                    child: LinearProgressIndicator(
                      value: (score.toDouble() / 5).clamp(0.0, 1.0),
                      minHeight: 5,
                      backgroundColor: AppColors.border,
                      valueColor: AlwaysStoppedAnimation<Color>(scoreColor),
                    ),
                  ),
                ] else
                  Icon(
                    videoUrl.isEmpty
                        ? Icons.videocam_off_outlined
                        : Icons.arrow_forward_rounded,
                    color: AppColors.textSecondary,
                    size: 19,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.background,
        title: const Text('Recent Analyses'),
      ),
      body: user == null
          ? _buildMessageState(
              icon: Icons.lock_outline_rounded,
              title: 'Sign in to continue',
              message:
                  'Your batting sessions will appear here after you log in.',
              accent: AppColors.purple,
            )
          : StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance
                  .collection('users')
                  .doc(user.uid)
                  .collection('videos')
                  .orderBy('uploadedAt', descending: true)
                  .snapshots(),
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return _buildMessageState(
                    icon: Icons.cloud_off_rounded,
                    title: 'Sessions unavailable',
                    message: 'Could not load your videos. Please try again.',
                    accent: AppColors.error,
                  );
                }

                if (snapshot.connectionState == ConnectionState.waiting &&
                    !snapshot.hasData) {
                  return const Center(
                    child: CircularProgressIndicator(
                      color: AppColors.cyan,
                      strokeWidth: 2.5,
                    ),
                  );
                }

                final videos = snapshot.data?.docs ?? [];
                if (videos.isEmpty) return _buildEmptyState();

                return SafeArea(
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          AppSpacing.lg,
                          AppSpacing.md,
                          AppSpacing.lg,
                          AppSpacing.sm,
                        ),
                        child: SectionHeader(
                          title: 'Your Sessions',
                          subtitle: 'Tap a clip to view its batting analysis',
                          trailing: StatusPill(
                            label:
                                '${videos.length} ${videos.length == 1 ? 'CLIP' : 'CLIPS'}',
                            color: AppColors.cyan,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 620),
                            child: ListView.builder(
                              padding: const EdgeInsets.fromLTRB(
                                AppSpacing.lg,
                                AppSpacing.xs,
                                AppSpacing.lg,
                                AppSpacing.lg,
                              ),
                              itemCount: videos.length,
                              itemBuilder: (context, index) {
                                return _buildSessionCard(
                                  context: context,
                                  user: user,
                                  document: videos[index],
                                );
                              },
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}

class _MetadataLabel extends StatelessWidget {
  const _MetadataLabel({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: AppColors.textSecondary),
        const SizedBox(width: 4),
        Text(
          label,
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 10),
        ),
      ],
    );
  }
}
