import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:freely/core/storage/encrypted_database_session.dart';

final FutureProvider<EncryptedDatabaseSession>
encryptedDatabaseSessionProvider =
    FutureProvider.autoDispose<EncryptedDatabaseSession>(
      retry: (count, error) => null,
      (ref) async {
        var disposed = false;
        EncryptedDatabaseSession? session;
        ref.onDispose(() {
          disposed = true;
          if (session != null) unawaited(session.release());
        });
        final opened = await EncryptedDatabaseSession.open();
        if (disposed) {
          await opened.release();
          throw StateError('Storage session disposed');
        }
        session = opened;
        return opened;
      },
    );
