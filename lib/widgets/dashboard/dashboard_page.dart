import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/tutorial_video_config.dart';
import '../../models/university_video.dart';
import '../../services/tutorial_settings_service.dart';
import '../../services/university_service.dart';
import '../../utils/responsive_utils.dart';
import 'dashboard_notifications.dart';
import 'dashboard_palette.dart';
import 'dashboard_quick_actions.dart';
import 'dashboard_reading_stats.dart';
import 'dashboard_tasks_schedule.dart';
import 'dashboard_top_bar.dart';
import '../viewer_components/youtube_player_w.dart';

/// The tier and the horizontal inset the dashboard uses at [width].
///
/// Public and pure so the responsive test can assert the real contract instead
/// of re-deriving it: the sections branch on [ContentSize], and the inset is
/// what centres the column once the window is wider than the design.
({ContentSize size, double sidePad}) dashboardFrameFor(double width) {
  final size = ContentBreakpoints.of(width);
  final sidePad = width > kDashboardContentMaxWidth
      ? (width - kDashboardContentMaxWidth) / 2
      : kDashboardPagePadding;
  return (size: size, sidePad: sidePad);
}

/// The redesigned dashboard.
///
/// One scroll view, one pinned navbar, then the sections in the order the page
/// shows them: quick actions, today's tasks beside the schedule, and the reading
/// statistics last — the day's plan is what the user opens the dashboard for,
/// and the statistics are history, so they sit at the bottom, read on purpose
/// rather than on the way past.
/// The library is not here any more — it is reached from the app's own sidebar —
/// and announcements are behind the navbar's bell.
///
/// The page owns its background rather than relying on the app's `scaffold`
/// colour, because the design pins the dashboard to a dark palette and the app
/// also has a light mode.
class DashboardPage extends StatefulWidget {
  const DashboardPage({super.key});

  @override
  State<DashboardPage> createState() => _DashboardPageState();
}

class _DashboardPageState extends State<DashboardPage> {
  /// Held here rather than built inside `build` because a `GlobalKey` is an
  /// identity: a fresh one on every rebuild would remount the bell, which drops
  /// its Firestore subscription and its unread count mid-scroll.
  final GlobalKey<NotificationBellState> _bellKey =
      GlobalKey<NotificationBellState>();

  /// One controller for both the scroll view and its `Scrollbar`.
  ///
  /// They must share it. A `Scrollbar` with no controller falls back to the
  /// route's `PrimaryScrollController` (injected per route, see
  /// `routes.dart`), while a `CustomScrollView` with no controller takes the
  /// primary only on the platforms `PrimaryScrollController.shouldInherit`
  /// allows — Windows is not one of them, so it made its own internal
  /// controller instead. The bar then watched a controller with no position
  /// attached and threw "has no ScrollPosition attached" on the first drag,
  /// and its thumb never painted. Passing the same controller to both is the
  /// fix, and it is deliberately explicit rather than relying on the
  /// inheritance rule that caused this.
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: DashboardColors.background,
      // Measured on the space the dashboard actually gets, not on the window:
      // the sidebar takes 288px of it, and on a 1100px screen that is the
      // difference between two columns that fit and two that do not. One
      // `LayoutBuilder` above the scroll view, because both the pinned navbar and
      // the sections need the same answer and the navbar is built by a delegate
      // that cannot see the sliver's constraints.
      child: LayoutBuilder(
        builder: (context, viewport) {
          final width = viewport.maxWidth;
          // One answer for the whole page, on the width the page was given:
          // the navbar, the sections and their internal grids all branch on
          // this instead of each re-deriving a breakpoint from the window.
          final frame = dashboardFrameFor(width);
          final size = frame.size;
          // Centre the column on ultra-wide windows instead of letting it
          // stretch; the same inset the pinned bar uses, so the two line up.
          final sidePad = frame.sidePad;

          return NotificationListener<ScrollNotification>(
            // Not `ScrollUpdateNotification`: that fires on every pixel of
            // wheel movement, and a panel that closes one frame after a
            // deliberate scroll started is fine, while closing mid-flick is not.
            // `ScrollStart` is the gesture, not the position.
            onNotification: (notification) {
              if (notification is ScrollStartNotification) {
                _bellKey.currentState?.close();
              }
              return false;
            },
            child: Scrollbar(
              // A dashboard this long is read by scrolling, and the default
              // scrollbar on a dark page is a grey slab that sits over the cards.
              // `interactive` because this is a desktop target and the wheel is
              // the input.
              interactive: true,
              // The same controller the scroll view below uses; see its field.
              controller: _scrollController,
              child: CustomScrollView(
                controller: _scrollController,
                slivers: [
                  SliverPersistentHeader(
                    // The header's height comes from its delegate's extents; the
                    // widget itself only carries `pinned` and who builds the bar.
                    pinned: true,
                    delegate: _TopBarDelegate(
                      isDarkMode:
                          Theme.of(context).brightness == Brightness.dark,
                      size: size,
                      sidePadding: sidePad,
                      contentWidth: width,
                      bellKey: _bellKey,
                    ),
                  ),
                  SliverPadding(
                    padding: EdgeInsets.symmetric(
                      horizontal: sidePad,
                      vertical: kDashboardPagePadding,
                    ),
                    sliver: SliverList.list(
                      children: [
                        DashboardQuickActions(size: size),
                        const SizedBox(height: kDashboardSectionGap),
                        DashboardTasksAndSchedule(size: size),
                        const SizedBox(height: kDashboardSectionGap),
                        DashboardReadingStats(size: size),
                        const SizedBox(height: kDashboardSectionGap),
                        StreamBuilder<TutorialVideoConfig>(
                          stream: TutorialSettingsService().watchTutorial(),
                          builder: (context, snapshot) => _TutorialButton(
                            config: snapshot.data,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _TutorialButton extends StatelessWidget {
  const _TutorialButton({this.config});

  final TutorialVideoConfig? config;

  @override
  Widget build(BuildContext context) {
    final url = config?.youtubeUrl ?? '';
    final videoId = UniversityService.videoIdFromUrl(url);
    final enabled = videoId != null;

    return Semantics(
      button: true,
      enabled: enabled,
      label: 'شرح استخدام التطبيق',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('dashboard-tutorial-button'),
          onTap: enabled
              ? () => showYouTubeVideoPlayer(
                  context,
                  UniversityVideo(
                    id: 'dashboard-tutorial',
                    universityId: '',
                    folderId: '',
                    title: 'شرح استخدام التطبيق',
                    videoId: videoId,
                    videoUrl: url,
                    uploadedBy: '',
                    uploadedAt: DateTime.now(),
                  ),
                )
              : null,
          borderRadius: BorderRadius.circular(16),
          child: Container(
            constraints: const BoxConstraints(minHeight: 104),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
            decoration: DashboardColors.card(
              radius: 16,
              fill: enabled
                  ? DashboardColors.accent.withValues(alpha: 0.16)
                  : DashboardColors.surface,
            ).copyWith(
              border: Border.all(
                color: enabled
                    ? DashboardColors.accent
                    : DashboardColors.border,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  LucideIcons.clapperboard,
                  size: 32,
                  color: enabled
                      ? DashboardColors.accentSoft
                      : DashboardColors.subtitle,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'شرح استخدام التطبيق',
                        style: TextStyle(
                          color: enabled
                              ? DashboardColors.title
                              : DashboardColors.subtitle,
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        enabled
                            ? 'شاهد الفيديو التعريفي داخل التطبيق'
                            : 'سيظهر الفيديو هنا عند إضافته من الإعدادات',
                        style: const TextStyle(
                          color: DashboardColors.subtitle,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  LucideIcons.chevronLeft,
                  color: enabled
                      ? DashboardColors.accentSoft
                      : DashboardColors.subtitle,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _TopBarDelegate extends SliverPersistentHeaderDelegate {
  const _TopBarDelegate({
    required this.isDarkMode,
    required this.size,
    required this.sidePadding,
    required this.contentWidth,
    required this.bellKey,
  });

  final bool isDarkMode;
  final ContentSize size;
  final double sidePadding;
  final double contentWidth;
  final GlobalKey<NotificationBellState> bellKey;

  @override
  double get minExtent => kDashboardNavBarHeight;

  @override
  double get maxExtent => kDashboardNavBarHeight;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    return DashboardTopBar(
      isDarkMode: isDarkMode,
      size: size,
      sidePadding: sidePadding,
      contentWidth: contentWidth,
      bellKey: bellKey,
    );
  }

  @override
  bool shouldRebuild(covariant _TopBarDelegate oldDelegate) {
    // The key is compared by identity, and the page reuses one key for the
    // bar's whole lifetime, so this term only fires if the key genuinely
    // changed — which is what should remount the bell.
    return oldDelegate.isDarkMode != isDarkMode ||
        oldDelegate.size != size ||
        oldDelegate.sidePadding != sidePadding ||
        oldDelegate.contentWidth != contentWidth ||
        oldDelegate.bellKey != bellKey;
  }
}
