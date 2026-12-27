import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trainy/themes/app_theme.dart';
import 'package:trainy/widgets/trainy_icon.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets('back button is accessible with 200% text, dark=$dark', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 740);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      var actions = 0;
      const accent = Color(0xFFFF5B20);
      final theme = dark ? AppTheme.dark(accent) : AppTheme.light(accent);
      Widget app({bool reduceMotion = false}) => MaterialApp(
        theme: theme,
        builder:
            (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: reduceMotion,
                textScaler: const TextScaler.linear(2),
              ),
              child: child!,
            ),
        home: Scaffold(
          appBar: AppBar(
            leading: BackButton(onPressed: () => actions++),
            title: const Text('Trainingsplan'),
          ),
        ),
      );
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      expect(
        tester.widget<TrainyIcon>(find.byType(TrainyIcon)).symbol,
        TrainySymbol.back,
      );
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      final overlays = [
        theme.iconButtonTheme.style!.overlayColor!,
        theme.navigationBarTheme.overlayColor!,
      ];
      for (final overlay in overlays) {
        expect(overlay.resolve({WidgetState.pressed}), Colors.transparent);
        expect(overlay.resolve({WidgetState.focused})!.a, greaterThan(0));
      }
      final back = find.byType(BackButton);
      final feedback = find.descendant(
        of: back,
        matching: find.byType(AnimatedScale),
      );
      final down = await tester.startGesture(tester.getCenter(back));
      await tester.pump(const Duration(milliseconds: 150));
      expect(tester.widget<AnimatedScale>(feedback).scale, .96);
      await down.up();
      await tester.pumpAndSettle();
      expect(actions, 1);
      expect(tester.widget<AnimatedScale>(feedback).scale, 1);
      await tester.pumpWidget(app(reduceMotion: true));
      await tester.pumpAndSettle();
      expect(feedback, findsNothing);
      await tester.tap(back);
      expect(actions, 2);
      expect(tester.takeException(), isNull);
    });
  }
}
