import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/repositories/external_player.repository.dart';
import 'package:immich_mobile/platform/external_player_api.g.dart';
import 'package:mocktail/mocktail.dart';

import '../../utils.dart';

class _MockExternalPlayerHostApi extends Mock implements ExternalPlayerHostApi {}

void main() {
  late _MockExternalPlayerHostApi api;
  late ExternalPlayerRepository sut;

  setUp(() {
    api = _MockExternalPlayerHostApi();
    sut = ExternalPlayerRepository(api);
  });

  LocalAsset localVideo({bool isEdited = false}) => LocalAsset(
    id: '42',
    name: 'clip.mp4',
    type: .video,
    createdAt: TestUtils.yesterday(),
    updatedAt: TestUtils.now(),
    playbackStyle: .video,
    isEdited: isEdited,
  );

  RemoteAsset remoteVideo({String? localId}) => RemoteAsset(
    id: 'remote-1',
    localId: localId,
    name: 'clip.mp4',
    ownerId: 'owner-1',
    checksum: 'checksum-1',
    type: .video,
    createdAt: TestUtils.yesterday(),
    updatedAt: TestUtils.now(),
    isEdited: false,
  );

  group('isOnDevice', () {
    test('is true for a video with a copy on the device', () {
      expect(sut.isOnDevice(localVideo()), isTrue);
      expect(sut.isOnDevice(remoteVideo(localId: '42')), isTrue);
    });

    test('is false for a video that is only on the server', () {
      expect(sut.isOnDevice(remoteVideo()), isFalse);
    });

    test('is false for an edited video, whose edits only exist on the server', () {
      expect(sut.isOnDevice(localVideo(isEdited: true)), isFalse);
    });
  });

  group('openOnDevice', () {
    test('hands the local id over to the platform and maps its answer', () async {
      const answers = {
        ExternalPlayerOpenResult.opened: ExternalPlayerResult.opened,
        ExternalPlayerOpenResult.noPlayer: ExternalPlayerResult.noPlayer,
        ExternalPlayerOpenResult.notFound: ExternalPlayerResult.notFound,
      };

      for (final MapEntry(key: answer, value: expected) in answers.entries) {
        when(() => api.openLocalVideo('42')).thenAnswer((_) async => answer);

        expect(await sut.openOnDevice(localVideo()), expected);
      }
    });

    test('reports a missing file for an asset without a local id', () async {
      expect(await sut.openOnDevice(remoteVideo()), ExternalPlayerResult.notFound);
      verifyNever(() => api.openLocalVideo(any()));
    });

    test('reports a failure when the platform call throws', () async {
      when(() => api.openLocalVideo('42')).thenThrow(PlatformException(code: 'OPEN_FAILED'));

      expect(await sut.openOnDevice(localVideo()), ExternalPlayerResult.failed);
    });
  });

  group('openRemote', () {
    test('reports a missing file for an asset that is not on the server', () async {
      expect(await sut.openRemote(localVideo()), ExternalPlayerResult.notFound);
      verifyNever(() => api.openVideoFile(any()));
    });
  });
}
