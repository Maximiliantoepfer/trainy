import 'package:flutter/material.dart';
import '../screens/plan_home_screen.dart';
import '../screens/training_library_screen.dart';
import '../l10n/plan_l10n.dart';
import '../screens/progress_screen.dart';
import '../screens/training_plan_screen.dart';
import '../l10n/planning_l10n.dart';
import '../l10n/l10n.dart';
import '../widgets/trainy_icon.dart';

class MainNavigation extends StatefulWidget {
  const MainNavigation({super.key, this.startInTraining = false});
  final bool startInTraining;

  @override
  State<MainNavigation> createState() => _MainNavigationState();
}

class _MainNavigationState extends State<MainNavigation> {
  late int _index;
  late final PageController _pageController;

  DateTime? _calendarDate;

  void _openCalendar(DateTime date) {
    setState(() => _calendarDate = date);
    _go(1);
  }

  List<Widget> get _pages => [
    PlanHomeScreen(onOpenCalendar: _openCalendar, onFreeSession: () => _go(2)),
    TrainingPlanScreen(
      key: ValueKey(_calendarDate),
      initialDate: _calendarDate,
    ),
    const TrainingLibraryScreen(),
    ProgressScreen(onSwipePastStart: () => _go(2)),
  ];

  void _go(int index) {
    if (index == _index) return;
    if (MediaQuery.disableAnimationsOf(context) || (index - _index).abs() > 1) {
      _pageController.jumpToPage(index);
    } else {
      _pageController.animateToPage(
        index,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _index = widget.startInTraining ? 2 : 0;
    _pageController = PageController(initialPage: _index);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Scaffold(
      body: PageView(
        controller: _pageController,
        physics: const ClampingScrollPhysics(),
        onPageChanged: (i) => setState(() => _index = i),
        children: _pages,
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: _go,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysHide,
        height: 64,
        indicatorShape: const StadiumBorder(),
        indicatorColor: Theme.of(
          context,
        ).colorScheme.primary.withValues(alpha: .12),
        destinations: [
          NavigationDestination(
            icon: const TrainyIcon(TrainySymbol.home),
            selectedIcon: const TrainyIcon(TrainySymbol.home, filled: true),
            label: context.plan('today'),
          ),
          NavigationDestination(
            icon: const TrainyIcon(TrainySymbol.plan),
            selectedIcon: const TrainyIcon(TrainySymbol.plan, filled: true),
            label: context.planning('planTab'),
          ),
          NavigationDestination(
            icon: const TrainyIcon(TrainySymbol.training),
            selectedIcon: const TrainyIcon(TrainySymbol.training, filled: true),
            label: context.plan('training'),
          ),
          NavigationDestination(
            icon: const TrainyIcon(TrainySymbol.progress),
            selectedIcon: const TrainyIcon(TrainySymbol.progress, filled: true),
            label: l10n.progress,
          ),
        ],
      ),
    );
  }
}
