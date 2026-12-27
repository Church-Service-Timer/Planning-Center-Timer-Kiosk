import 'package:flutter/widgets.dart' hide Page;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show SwitchListTile;
import 'package:servicetimer/main.dart';
import 'package:servicetimer/src/api.dart';
import 'package:servicetimer/src/controller.dart';
import 'package:servicetimer/src/models.dart';
import 'package:servicetimer/src/operator.dart';

import 'operator_test.dart' show FakeOperatorPlatform, TestDevice;
import 'production_test.dart' show NativeFixture, ProductionApi;

class _ReportsApi extends ProductionApi {
  bool offered = true;
  Json settings = {'usage': true, 'crashes': false};
  final writes = <Json>[];

  @override
  Future<ApiResult> request(
    Kiosk kiosk,
    String path, {
    Json? body,
    String? cookie,
    String? networkToken,
  }) async {
    if (path == 'reports') {
      writes.add(body!);
      settings = {...settings, ...body};
      return ApiResult(settings, null);
    }
    final result = await super.request(
      kiosk,
      path,
      body: body,
      cookie: cookie,
      networkToken: networkToken,
    );
    return path == 'state' && offered
        ? ApiResult({...result.json, 'reports': settings}, result.cookie)
        : result;
  }
}

void main() {
  late _ReportsApi api;
  late TimerController controller;

  Future<void> openTools(WidgetTester tester) async {
    controller = TimerController(
      api,
      TestDevice(api.one),
      operatorSettings: OperatorSettings(
        platform: FakeOperatorPlatform(),
        productionPlatform: NativeFixture(),
      ),
    );
    await tester.pumpWidget(ServiceTimerApp(controller: controller));
    await tester.pumpAndSettle();
    await controller.select(api.one);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Production tools'));
    await tester.tap(find.text('Production tools'));
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  testWidgets('an administrator chooses what the kiosk may send', (
    tester,
  ) async {
    api = _ReportsApi()..role = 'admin';
    await openTools(tester);
    await tester.ensureVisible(find.text('Help improve Service Timer'));
    await tester.tap(find.text('Help improve Service Timer'));
    await tester.pumpAndSettle();
    List<bool> values() => tester
        .widgetList<SwitchListTile>(find.byType(SwitchListTile))
        .map((tile) => tile.value)
        .toList();
    expect(values(), [true, false]);
    await tester.tap(find.text('Send crash reports'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Share anonymous usage'));
    await tester.pumpAndSettle();
    expect(api.writes, [
      {'crashes': true},
      {'usage': false},
    ]);
    expect(values(), [false, true]);
    await close(tester);
  });

  testWidgets('operators and older kiosks have no such choice', (tester) async {
    for (final (role, offered) in [('operator', true), ('admin', false)]) {
      api = _ReportsApi()
        ..role = role
        ..offered = offered;
      await openTools(tester);
      expect(find.text('Help improve Service Timer'), findsNothing);
      expect(controller.reports, isNull);
      await close(tester);
    }
  });
}
