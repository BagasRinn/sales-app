import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:admin_web/core/design_system/widgets/app_card.dart';
import 'package:admin_web/core/design_system/widgets/app_choice_chip.dart';
import 'package:admin_web/core/design_system/widgets/app_sticky_header.dart';

void main() {
  // Regression: chip di header sticky kartu Pareto (Dashboard) tidak bisa
  // diklik saat header pinned. Penyebabnya Transform.translate dibungkus
  // SizedBox â€” hit-test SizedBox menolak titik di luar kotak layout aslinya,
  // padahal saat pinned header digeser jauh ke bawah.
  testWidgets('chip di header sticky tetap bisa diklik saat pinned', (
    tester,
  ) async {
    var omzetTaps = 0;
    var marginTaps = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                const SizedBox(height: 300),
                AppCard(
                  clipBehavior: Clip.none,
                  child: AppStickyHeader(
                    header: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: [
                          const Expanded(child: Text('Pareto Product')),
                          AppChoiceChip(
                            label: 'Omzet',
                            dense: true,
                            selected: true,
                            onSelected: () => omzetTaps++,
                          ),
                          const SizedBox(width: 8),
                          AppChoiceChip(
                            label: 'Margin',
                            dense: true,
                            onSelected: () => marginTaps++,
                          ),
                        ],
                      ),
                    ),
                    child: Column(
                      children: [
                        for (var i = 0; i < 50; i++)
                          SizedBox(
                            height: 40,
                            width: double.infinity,
                            child: Text('baris $i'),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 300),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // Baseline: sebelum scroll, chip juga harus bisa diklik.
    await tester.tap(find.text('Omzet'));
    await tester.pump();
    expect(omzetTaps, 1);

    // Scroll supaya header kartu menempel (pinned) di tepi atas viewport.
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -500),
    );
    await tester.pump();

    await tester.tap(find.text('Omzet'));
    await tester.pump();
    expect(omzetTaps, 2, reason: 'chip Omzet harus bisa diklik saat pinned');

    await tester.tap(find.text('Margin'));
    await tester.pump();
    expect(marginTaps, 1, reason: 'chip Margin harus bisa diklik saat pinned');
  });
}
