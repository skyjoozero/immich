import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/infrastructure/repositories/external_player.repository.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';

final externalPlayerRepositoryProvider = Provider<ExternalPlayerRepository>(
  (ref) => ExternalPlayerRepository(ref.watch(externalPlayerApiProvider)),
);
