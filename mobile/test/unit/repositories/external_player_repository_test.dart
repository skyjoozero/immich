import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/data/db/main/database.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/infrastructure/repositories/external_player.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/platform/external_player_api.g.dart';
import 'package:mocktail/mocktail.dart';

import '../../utils.dart';

class _MockExternalPlayerHostApi extends Mock implements ExternalPlayerHostApi {}

void main() {
  late _MockExternalPlayerHostApi api;
  late ExternalPlayerRepository sut;

  setUpAll(() async {
    // The urls of the server videos are built from the stored endpoint
    final db = Drift(DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: StoreRepository(db), listenUpdates: false);
    await StoreService.I.put(StoreKey.serverEndpoint, 'http://localhost:3000');
  });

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

  group('openStream', () {
    test('streams the original or the playback copy of the server', () async {
      when(() => api.openVideoStream(any(), any())).thenAnswer((_) async => ExternalPlayerOpenResult.opened);

      expect(await sut.openStream(remoteVideo(), original: true), ExternalPlayerResult.opened);
      expect(await sut.openStream(remoteVideo(), original: false), ExternalPlayerResult.opened);

      final urls = verify(() => api.openVideoStream(captureAny(), 'clip.mp4')).captured.cast<String>();
      expect(urls[0], startsWith('http://localhost:3000/assets/remote-1/original'));
      expect(urls[1], startsWith('http://localhost:3000/assets/remote-1/video/playback'));
    });

    test('reports a server that cannot stream, so the caller can download instead', () async {
      when(() => api.openVideoStream(any(), any())).thenAnswer((_) async => ExternalPlayerOpenResult.unsupported);

      expect(await sut.openStream(remoteVideo(), original: true), ExternalPlayerResult.unsupported);
    });

    test('reports a failure when the platform call throws', () async {
      when(() => api.openVideoStream(any(), any())).thenThrow(PlatformException(code: 'IO'));

      expect(await sut.openStream(remoteVideo(), original: true), ExternalPlayerResult.failed);
    });

    test('reports a missing file for an asset that is not on the server', () async {
      expect(await sut.openStream(localVideo(), original: true), ExternalPlayerResult.notFound);
      verifyNever(() => api.openVideoStream(any(), any()));
    });
  });

  group('openRemote', () {
    test('reports a missing file for an asset that is not on the server', () async {
      expect(await sut.openRemote(localVideo()), ExternalPlayerResult.notFound);
      verifyNever(() => api.openVideoFile(any()));
    });
  });
}
