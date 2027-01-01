import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:iconsax/iconsax.dart';

import '../../features/auth/providers/auth_provider.dart';
import '../../features/notifications/providers/notification_provider.dart';
import '../../core/providers/settings_provider.dart';
import '../../core/theme/app_theme.dart';
import 'common_widgets.dart';

class _NavColors {
  static const home = Color(0xFF4F46E5);
  static const notifications = Color(0xFFE11D48);
  static const employees = Color(0xFF0D9488);
  static const attendance = Color(0xFF10B981);
  static const leave = Color(0xFFF97316);
  static const tasks = Color(0xFF2563EB);
  static const projects = Color(0xFF7C3AED);
  static const salary = Color(0xFF16A34A);
  static const performance = Color(0xFFD97706);
  static const notices = Color(0xFF0284C7);
  static const calendar = Color(0xFF0891B2);
  static const policy = Color(0xFF6366F1);
  static const feedback = Color(0xFFDB2777);
  static const profile = Color(0xFF0F766E);
  static const more = Color(0xFF4F46E5);
}

class AppShell extends ConsumerWidget {
  final Widget child;
  const AppShell({super.key, required this.child});

  bool _isRouteSelected(String route, String location) {
    if (route == '/') return location == '/';
    return location.startsWith(route);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(authProvider);
    final user = authState.user;
    if (user == null) {
      return Scaffold(
        backgroundColor: context.bg,
        body: const Center(
          child: CircularProgressIndicator(color: AppColors.primary),
        ),
      );
    }
    ref.watch(notificationsProvider);
    final unreadCount = ref.watch(unreadCountProvider);
    final location = GoRouterState.of(context).matchedLocation;
    final isAdmin = user.canManage;
    final isFinance = user.isFinanceRole && !isAdmin;
    final isReviewer =
        user.isPerformanceReviewerRole && !isAdmin && !isFinance;
    final orgSettings = ref.watch(orgSettingsProvider);

    final notifItem = _NavItem(
      '/notifications',
      Iconsax.notification,
      'Notifications',
      _NavColors.notifications,
      badge: unreadCount,
    );

    final financeSections = [
      _NavSection(null, [notifItem]),
      const _NavSection('Finance', [
        _NavItem('/salary', Iconsax.wallet_3, 'Accounts & Payroll',
            _NavColors.salary),
        _NavItem('/profile', Iconsax.user, 'Profile', _NavColors.profile),
      ]),
    ];

    final reviewerSections = [
      _NavSection(null, [notifItem]),
      const _NavSection('Review', [
        _NavItem('/performance', Iconsax.star1, 'Performance',
            _NavColors.performance),
        _NavItem('/profile', Iconsax.user, 'Profile', _NavColors.profile),
      ]),
    ];

    final employeeSections = [
      _NavSection(null, [
        const _NavItem('/', Iconsax.home_2, 'Home', _NavColors.home),
        notifItem,
      ]),
      const _NavSection('Workspace', [
        _NavItem(
            '/attendance', Iconsax.clock, 'Attendance', _NavColors.attendance),
        _NavItem(
            '/leave', Iconsax.calendar_remove, 'Leave', _NavColors.leave),
        _NavItem('/tasks', Iconsax.task_square, 'Tasks', _NavColors.tasks),
        _NavItem(
            '/projects', Iconsax.folder_open, 'Projects', _NavColors.projects),
      ]),
      _NavSection('Pay & Growth', [
        const _NavItem('/salary', Iconsax.wallet_3, 'Payslips', _NavColors.salary),
        if (orgSettings.enableDailyPerformance)
          const _NavItem('/performance', Iconsax.star1, 'Performance',
              _NavColors.performance),
      ]),
      const _NavSection('Company', [
        _NavItem(
            '/noticeboard', Iconsax.message_text, 'Notices', _NavColors.notices),
        _NavItem(
            '/calendar', Iconsax.calendar, 'Nepali Calendar', _NavColors.calendar),
        _NavItem(
            '/policy', Iconsax.document_text, 'Policy', _NavColors.policy),
        _NavItem('/feedback', Iconsax.message_question, 'Feedback',
            _NavColors.feedback),
        _NavItem('/profile', Iconsax.user, 'Profile', _NavColors.profile),
      ]),
    ];

    final adminSections = [
      _NavSection(null, [
        const _NavItem('/', Iconsax.home_2, 'Dashboard', _NavColors.home),
        notifItem,
      ]),
      const _NavSection('Workspace', [
        _NavItem(
            '/employees', Iconsax.people, 'Employees', _NavColors.employees),
        _NavItem(
            '/attendance', Iconsax.clock, 'Attendance', _NavColors.attendance),
        _NavItem(
            '/leave', Iconsax.calendar_remove, 'Leaves', _NavColors.leave),
        _NavItem('/tasks', Iconsax.task_square, 'Tasks', _NavColors.tasks),
        _NavItem(
            '/projects', Iconsax.folder_open, 'Projects', _NavColors.projects),
      ]),
      const _NavSection('Pay & Growth', [
        _NavItem('/salary', Iconsax.wallet_3, 'Accounts', _NavColors.salary),
        _NavItem('/performance', Iconsax.star1, 'Performance',
            _NavColors.performance),
      ]),
      const _NavSection('Company', [
        _NavItem(
            '/noticeboard', Iconsax.message_text, 'Notices', _NavColors.notices),
        _NavItem(
            '/calendar', Iconsax.calendar, 'Nepali Calendar', _NavColors.calendar),
        _NavItem(
            '/policy', Iconsax.document_text, 'Policy', _NavColors.policy),
        _NavItem('/feedback', Iconsax.message_question, 'Feedback',
            _NavColors.feedback),
        _NavItem('/profile', Iconsax.user, 'Profile', _NavColors.profile),
      ]),
    ];

    final navSections = isAdmin
        ? adminSections
        : isFinance
            ? financeSections
            : isReviewer
                ? reviewerSections
                : employeeSections;

    final isMobile = MediaQuery.of(context).size.width < 768;

    Widget sidebarContent = Container(
      color: context.surface,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Logo Header
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
              child: Row(
                children: [
                  Image.asset(
                    'assets/images/logo.png',
                    height: 36,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.high,
                    color: context.isDark ? Colors.white : null,
                    colorBlendMode: context.isDark ? BlendMode.srcIn : null,
                    errorBuilder: (context, error, stackTrace) => Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: AppColors.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(Iconsax.box,
                          color:
                              context.isDark ? Colors.white : AppColors.primary,
                          size: 24),
                    ),
                  ),
                ],
              ),
            ),

            // Fiscal Calendar Filter Picker
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 4),
              child: GlobalMonthYearPicker(),
            ),
            const SizedBox(height: 6),
            Divider(color: context.border, height: 1, indent: 14, endIndent: 14),

            // Grouped Colored Navigation Menu
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                children: [
                  for (final section in navSections) ...[
                    if (section.title != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 14, 10, 6),
                        child: Text(
                          section.title!.toUpperCase(),
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.7,
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                    for (final item in section.items)
                      _DrawerNavTile(
                        item: item,
                        selected: _isRouteSelected(item.route, location),
                        onTap: () {
                          if (isMobile) Navigator.pop(context);
                          context.go(item.route);
                        },
                      ),
                  ],
                ],
              ),
            ),

            Divider(color: context.border, height: 1, indent: 14, endIndent: 14),

            // User Info, Theme Toggle & Logout Footer Card
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: context.card,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: context.border),
                ),
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 17,
                      backgroundColor: AppColors.primary,
                      backgroundImage: user.profilePicture != null
                          ? NetworkImage(user.profilePicture!)
                          : null,
                      child: user.profilePicture == null
                          ? Text(
                              user.firstName.isNotEmpty
                                  ? user.firstName[0].toUpperCase()
                                  : 'U',
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                            )
                          : null,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            user.fullName.isNotEmpty
                                ? user.fullName
                                : 'My Account',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 12.5,
                              color: context.textPrimary,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            isAdmin
                                ? 'Administrator'
                                : isFinance
                                    ? 'Finance Manager'
                                    : isReviewer
                                        ? 'Performance Reviewer'
                                        : 'Team Member',
                            style: const TextStyle(
                              fontSize: 10.5,
                              color: AppColors.textSecondary,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    const ThemeToggleBtn(),
                    const SizedBox(width: 4),
                    IconButton(
                      icon: const _IconBadge(
                        icon: Iconsax.logout,
                        color: AppColors.error,
                        size: 30,
                        iconSize: 16,
                      ),
                      tooltip: 'Log out',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      onPressed: () async {
                        if (isMobile) Navigator.pop(context);
                        await ref.read(authProvider.notifier).logout();
                        if (context.mounted) {
                          context.go('/login');
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );

    // ── Mobile View ──────────────────────────────────────────────────────────
    if (isMobile) {
      final primaryMobileItems = isAdmin
          ? [
              const _NavItem('/', Iconsax.home_2, 'Home', _NavColors.home),
              const _NavItem(
                  '/employees', Iconsax.people, 'Staff', _NavColors.employees),
              const _NavItem('/attendance', Iconsax.clock, 'Attendance',
                  _NavColors.attendance),
              const _NavItem('/leave', Iconsax.calendar_remove, 'Leaves',
                  _NavColors.leave),
              const _NavItem(
                  '/salary', Iconsax.wallet_3, 'Accounts', _NavColors.salary),
              const _NavItem('/more', Iconsax.element_plus, 'More', _NavColors.more),
            ]
          : isFinance
              ? [
                  const _NavItem('/salary', Iconsax.wallet_3, 'Accounts',
                      _NavColors.salary),
                  const _NavItem('/notifications', Iconsax.notification, 'Alerts',
                      _NavColors.notifications),
                  const _NavItem(
                      '/profile', Iconsax.user, 'Profile', _NavColors.profile),
                ]
              : isReviewer
                  ? [
                      const _NavItem('/performance', Iconsax.star1, 'Performance',
                          _NavColors.performance),
                      const _NavItem('/notifications', Iconsax.notification, 'Alerts',
                          _NavColors.notifications),
                      const _NavItem('/profile', Iconsax.user, 'Profile',
                          _NavColors.profile),
                    ]
                  : [
                      const _NavItem('/', Iconsax.home_2, 'Home', _NavColors.home),
                      const _NavItem('/attendance', Iconsax.clock, 'Attendance',
                          _NavColors.attendance),
                      const _NavItem('/leave', Iconsax.calendar_remove, 'Leave',
                          _NavColors.leave),
                      const _NavItem('/tasks', Iconsax.task_square, 'Tasks',
                          _NavColors.tasks),
                      const _NavItem('/projects', Iconsax.folder_open, 'Projects',
                          _NavColors.projects),
                    ];

      final bottomIndex = primaryMobileItems.indexWhere((i) {
        if (i.route == '/more') return false;
        return _isRouteSelected(i.route, location);
      });

      return Scaffold(
        backgroundColor: context.bg,
        drawer: Drawer(
          backgroundColor: context.surface,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.horizontal(right: Radius.circular(24)),
          ),
          child: sidebarContent,
        ),
        appBar: AppBar(
          backgroundColor: context.surface,
          elevation: 0,
          scrolledUnderElevation: 0,
          leading: Builder(
            builder: (ctx) => IconButton(
              icon: const Icon(Iconsax.menu_1,
                  color: AppColors.primary, size: 22),
              tooltip: 'Open Navigation Drawer',
              onPressed: () => Scaffold.of(ctx).openDrawer(),
            ),
          ),
          titleSpacing: 0,
          title: Row(
            children: [
              Image.asset(
                'assets/images/logo.png',
                height: 30,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.high,
                color: context.isDark ? Colors.white : null,
                colorBlendMode: context.isDark ? BlendMode.srcIn : null,
                errorBuilder: (context, error, stackTrace) => Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(Iconsax.box,
                      color: context.isDark ? Colors.white : AppColors.primary,
                      size: 18),
                ),
              ),
            ],
          ),
          actions: [
            IconButton(
              icon: Badge(
                isLabelVisible: unreadCount > 0,
                backgroundColor: _NavColors.notifications,
                label: Text(
                  unreadCount > 99 ? '99+' : '$unreadCount',
                  style: const TextStyle(
                      fontSize: 10, fontWeight: FontWeight.bold),
                ),
                child: Icon(
                  Iconsax.notification,
                  color: location == '/notifications' || unreadCount > 0
                      ? _NavColors.notifications
                      : AppColors.textSecondary,
                  size: 20,
                ),
              ),
              tooltip: 'Notifications',
              onPressed: () => context.go('/notifications'),
            ),
            const ThemeToggleBtn(),
            const SizedBox(width: 8),
          ],
        ),
        body: child,
        bottomNavigationBar: Container(
          decoration: BoxDecoration(
            color: context.surface,
            border: Border(top: BorderSide(color: context.border, width: 1)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.06),
                blurRadius: 10,
                offset: const Offset(0, -2),
              ),
            ],
          ),
          child: SafeArea(
            child: SizedBox(
              height: 62,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: List.generate(primaryMobileItems.length, (i) {
                  final item = primaryMobileItems[i];
                  final isMore = item.route == '/more';
                  final selected = !isMore && bottomIndex == i;

                  return Expanded(
                    child: InkWell(
                      onTap: () {
                        if (isMore) {
                          _showMoreNavigationSheet(
                              context, navSections, location, ref);
                        } else {
                          context.go(item.route);
                        }
                      },
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 3),
                            decoration: BoxDecoration(
                              color: selected
                                  ? item.color.withValues(
                                      alpha: context.isDark ? 0.22 : 0.12)
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Icon(
                              item.icon,
                              size: 20,
                              color: selected
                                  ? item.color
                                  : AppColors.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 2),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                item.label,
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: selected
                                      ? FontWeight.w800
                                      : FontWeight.w500,
                                  color: selected
                                      ? item.color
                                      : AppColors.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }),
              ),
            ),
          ),
        ),
      );
    }

    // ── Desktop / Tablet: permanent refined sidebar ──────────────────────────
    return Scaffold(
      backgroundColor: context.bg,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(width: 268, child: sidebarContent),
          Container(width: 1, color: context.border),
          Expanded(
            child: child,
          ),
        ],
      ),
    );
  }

  void _showMoreNavigationSheet(
    BuildContext context,
    List<_NavSection> navSections,
    String location,
    WidgetRef ref,
  ) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.82,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: context.border,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'All Modules & Navigation',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: ctx.textPrimary,
                        ),
                      ),
                      const ThemeToggleBtn(),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const GlobalMonthYearPicker(),
                  const SizedBox(height: 10),
                  Divider(color: ctx.border, height: 1),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      children: [
                        for (final section in navSections) ...[
                          if (section.title != null)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(10, 12, 10, 6),
                              child: Text(
                                section.title!.toUpperCase(),
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.7,
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            ),
                          for (final item in section.items)
                            _DrawerNavTile(
                              item: item,
                              selected: _isRouteSelected(item.route, location),
                              onTap: () {
                                Navigator.pop(ctx);
                                context.go(item.route);
                              },
                            ),
                        ],
                      ],
                    ),
                  ),
                  Divider(color: ctx.border, height: 1),
                  const SizedBox(height: 6),
                  _DrawerNavTile(
                    item: const _NavItem(
                        '/login', Iconsax.logout, 'Log Out', AppColors.error),
                    danger: true,
                    onTap: () async {
                      Navigator.pop(ctx);
                      await ref.read(authProvider.notifier).logout();
                      if (context.mounted) {
                        context.go('/login');
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _NavItem {
  final String route;
  final IconData icon;
  final String label;
  final Color color;
  final int badge;

  const _NavItem(
    this.route,
    this.icon,
    this.label,
    this.color, {
    this.badge = 0,
  });
}

class _NavSection {
  final String? title;
  final List<_NavItem> items;
  const _NavSection(this.title, this.items);
}

class _IconBadge extends StatelessWidget {
  final IconData icon;
  final Color color;
  final double size;
  final double iconSize;
  final bool selected;

  const _IconBadge({
    required this.icon,
    required this.color,
    this.size = 32,
    this.iconSize = 17,
    this.selected = false,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDark;
    final bgAlpha = selected
        ? (isDark ? 0.28 : 0.18)
        : (isDark ? 0.18 : 0.11);

    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: bgAlpha),
        borderRadius: BorderRadius.circular(10),
        border: selected
            ? Border.all(color: color.withValues(alpha: 0.35), width: 1)
            : null,
      ),
      alignment: Alignment.center,
      child: Icon(icon, color: color, size: iconSize),
    );
  }
}

class _DrawerNavTile extends StatelessWidget {
  final _NavItem item;
  final bool selected;
  final bool danger;
  final VoidCallback onTap;

  const _DrawerNavTile({
    required this.item,
    this.selected = false,
    this.danger = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = context.isDark;
    final radius = BorderRadius.circular(12);

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: selected
            ? item.color.withValues(alpha: isDark ? 0.18 : 0.10)
            : Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Row(
              children: [
                _IconBadge(
                  icon: item.icon,
                  color: item.color,
                  selected: selected,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    item.label,
                    style: TextStyle(
                      color: (selected || danger)
                          ? item.color
                          : context.textPrimary,
                      fontSize: 13.5,
                      fontWeight: (selected || danger)
                          ? FontWeight.w800
                          : FontWeight.w600,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (item.badge > 0)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: item.color,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      item.badge > 99 ? '99+' : '${item.badge}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  )
                else if (selected)
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: item.color,
                      shape: BoxShape.circle,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
