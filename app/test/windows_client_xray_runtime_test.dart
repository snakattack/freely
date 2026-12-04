import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:freely/features/client_xray/data/windows_client_xray_runtime.dart';
import 'package:freely/features/connections/domain/client_connection_runtime.dart';

import 'xray_client_config_test.dart' as fixtures;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('freely/client_xray_test');
  late WindowsClientXrayRuntime runtime;
  late List<MethodCall> calls;
  late Future<Object?> Function(MethodCall) handler;
  final clean = <String, Object?>{
    'state': 'disconnected',
    'cleanupVerified': true,
    'recoveryRequired': false,
  };
  final ready = <String, Object?>{
    'state': 'connected',
    'sessionId': fixtures.sessionId,
    'mode': 'systemProxy',
    'runtimeAlive': true,
    'integrationReady': true,
    'trafficVerified': true,
    'recoveryRequired': false,
  };

  setUp(() {
    calls = [];
    handler = (call) async => call.method == 'connect' ? ready : clean;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) {
          calls.add(call);
          return handler(call);
        });
    runtime = WindowsClientXrayRuntime(channel: channel, isWindows: true);
  });

  tearDown(() async {
    handler = (_) async => clean;
    await runtime.dispose();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<PreparedClientConnection> prepare() => fixtures.builder().prepare(
    fixtures.profile(),
    ClientConnectionMode.systemProxy,
  );

  test(
    'connect requires native identity and all three readiness proofs',
    () async {
      expect((await runtime.recover()).verified, isTrue);
      expect((await runtime.connect(await prepare())).ready, isTrue);
      final arguments = calls.last.arguments as Map;
      expect(
        arguments.keys,
        unorderedEquals(['sessionId', 'mode', 'configuration', 'proxyPort']),
      );
      expect((await runtime.disconnect()).verified, isTrue);
      expect((await runtime.disconnect()).verified, isTrue);
    },
  );

  test('missing traffic proof never implies connected', () async {
    handler = (call) async =>
        call.method == 'connect' ? {...ready, 'trafficVerified': false} : clean;
    expect((await runtime.connect(await prepare())).ready, isFalse);
  });

  test('status monitor reports lost traffic proof', () async {
    final failures = <ClientRuntimeFailure>[];
    final subscription = runtime.failures.listen(failures.add);
    handler = (call) async => switch (call.method) {
      'connect' => ready,
      'status' => {...ready, 'trafficVerified': false},
      _ => clean,
    };
    final failure = runtime.failures.first;
    expect((await runtime.connect(await prepare())).ready, isTrue);
    await failure.timeout(const Duration(seconds: 5));
    expect(failures, hasLength(1));
    expect(failures.single.error, ClientConnectionError.connectivity);
    expect(failures.single.recoveryRequired, isTrue);
    await runtime.disconnect();
    await subscription.cancel();
  });

  test('late status failure after disconnect is ignored', () async {
    final pending = Completer<Object?>();
    final started = Completer<void>();
    final failures = <ClientRuntimeFailure>[];
    final subscription = runtime.failures.listen(failures.add);
    handler = (call) {
      if (call.method == 'status') {
        started.complete();
        return pending.future;
      }
      return Future.value(call.method == 'connect' ? ready : clean);
    };
    await runtime.connect(await prepare());
    await started.future.timeout(const Duration(seconds: 5));
    await runtime.disconnect();
    pending.complete({...ready, 'trafficVerified': false});
    await Future<void>.delayed(Duration.zero);
    expect(failures, isEmpty);
    await subscription.cancel();
  });

  test('foreign session reply fails conservatively', () async {
    handler = (call) async =>
        call.method == 'connect' ? {...ready, 'sessionId': 'foreign'} : clean;
    await expectLater(
      runtime.connect(await prepare()),
      throwsA(
        isA<ClientConnectionException>().having(
          (e) => e.recoveryRequired,
          'recovery required',
          isTrue,
        ),
      ),
    );
  });

  test(
    'late native connect reply cannot reactivate a disconnected session',
    () async {
      final pending = Completer<Object?>();
      handler = (call) =>
          call.method == 'connect' ? pending.future : Future.value(clean);
      final connecting = runtime.connect(await prepare());
      await Future<void>.delayed(Duration.zero);
      expect((await runtime.disconnect()).verified, isTrue);
      final assertion = expectLater(
        connecting,
        throwsA(
          isA<ClientConnectionException>().having(
            (e) => e.code,
            'code',
            ClientConnectionError.cancelled,
          ),
        ),
      );
      pending.complete(ready);
      await assertion;
    },
  );

  test(
    'raw platform failures and unknown error payloads are redacted',
    () async {
      handler = (_) async => throw PlatformException(
        code: 'raw-credential',
        message: fixtures.parameters.uuid,
        details: fixtures.parameters.publicKey,
      );
      try {
        await runtime.recover();
        fail('Expected safe failure');
      } on ClientConnectionException catch (error) {
        expect(error.code, ClientConnectionError.recoveryFailed);
        expect(error.recoveryRequired, isTrue);
        expect(error.toString(), isNot(contains(fixtures.parameters.uuid)));
        expect(
          error.toString(),
          isNot(contains(fixtures.parameters.publicKey)),
        );
      }
      handler = (_) async => {
        'error': 'secret payload',
        'recoveryRequired': false,
      };
      await expectLater(
        runtime.recover(),
        throwsA(
          isA<ClientConnectionException>().having(
            (e) => e.code,
            'code',
            ClientConnectionError.recoveryFailed,
          ),
        ),
      );
    },
  );

  test('cleanup requires actual disconnected restoration proof', () async {
    for (final value in [
      null,
      {'state': 'disconnected'},
      {...clean, 'cleanupVerified': false},
      {...clean, 'recoveryRequired': true},
      {...clean, 'state': 'connected'},
    ]) {
      handler = (_) async => value;
      if (value == null) {
        await expectLater(
          runtime.recover(),
          throwsA(isA<ClientConnectionException>()),
        );
      } else {
        expect((await runtime.recover()).verified, isFalse);
      }
    }
  });

  test('missing plugin is a safe runtime error', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await expectLater(
      runtime.recover(),
      throwsA(
        isA<ClientConnectionException>().having(
          (e) => e.code,
          'code',
          ClientConnectionError.runtimeMissing,
        ),
      ),
    );
  });

  test('unsupported platform never invokes native integration', () async {
    final other = WindowsClientXrayRuntime(channel: channel, isWindows: false);
    expect((await other.recover()).verified, isTrue);
    await expectLater(
      other.connect(await prepare()),
      throwsA(
        isA<ClientConnectionException>().having(
          (e) => e.code,
          'code',
          ClientConnectionError.unsupportedPlatform,
        ),
      ),
    );
    expect(calls, isEmpty);
    await other.dispose();
  });
}
