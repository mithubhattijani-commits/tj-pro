import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tj_pro/services/crash_guard.dart';
import 'package:tj_pro/services/remote_config_service.dart';

void main() {
  group('Admin banner override fetch (v1.32.0: silent + single-flight)', () {
    setUp(() {
      CrashGuard.resetDiagnosticsForTest();
      RemoteConfigService.refreshOverrideForTest = () async {};
      RemoteConfigService.adminBannerReaderForTest = null;
    });

    tearDown(() {
      RemoteConfigService.refreshOverrideForTest = null;
      RemoteConfigService.adminBannerReaderForTest = null;
      CrashGuard.resetDiagnosticsForTest();
    });

    test('a timing-out banner read records NO diagnostic', () async {
      RemoteConfigService.adminBannerReaderForTest = () async {
        throw TimeoutException('Future not completed');
      };
      final service = RemoteConfigService();
      await service.init();
      // The banner fetch is backgrounded (unawaited) by init().
      await Future<void>.delayed(const Duration(milliseconds: 300));

      // Only the banner source is asserted here: init() also runs
      // _loadFromCache, whose flutter_secure_storage read fails in
      // a plain unit test (no binding/plugin) and is recorded under
      // 'home.config' by pre-existing code — that is a different
      // boundary and is not what changed here.
      expect(
        CrashGuard.recentDiagnostics
            .where((d) => d.contains('home.banner')),
        isEmpty,
      );
    });

    test('concurrent cold starts fire only ONE banner query', () async {
      var calls = 0;
      RemoteConfigService.adminBannerReaderForTest = () async {
        calls++;
        await Future<void>.delayed(const Duration(milliseconds: 100));
        return null;
      };
      final service = RemoteConfigService();
      await Future.wait(<Future<void>>[service.init(), service.init()]);
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(calls, 1);
    });

    test('a successful read still applies the override', () async {
      RemoteConfigService.adminBannerReaderForTest = () async =>
          <String, dynamic>{
            'enabled': true,
            'image_url': 'https://example.invalid/banner.png',
            'link_url': 'https://example.invalid/',
          };
      final service = RemoteConfigService();
      await service.init();
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(
        service.config.advertisingBannerImageUrl,
        'https://example.invalid/banner.png',
      );
    });
  });
}
