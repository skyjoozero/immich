import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/infrastructure/repositories/external_player.repository.dart';
import 'package:immich_mobile/presentation/actions/action.widget.dart';
import 'package:immich_mobile/presentation/actions/open_in_external_player.action.dart';
import 'package:immich_mobile/providers/infrastructure/external_player.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_ui/immich_ui.dart';
import 'package:mocktail/mocktail.dart';

import '../../../utils.dart';
import '../../factories/remote_asset_factory.dart';
import '../presentation_context.dart';

class _MockExternalPlayerRepository extends Mock implements ExternalPlayerRepository {}

void main() {
  late PresentationContext context;
  late _MockExternalPlayerRepository externalPlayer;

  setUp(() async {
    context = await PresentationContext.create();
    externalPlayer = _MockExternalPlayerRepository();
  });

  tearDown(() async {
    await context.dispose();
  });

  LocalAsset deviceVideo({String? remoteId}) => LocalAsset(
    id: '42',
    name: 'clip.mp4',
    remoteId: remoteId,
    type: .video,
    createdAt: TestUtils.yesterday(),
    updatedAt: TestUtils.now(),
    playbackStyle: .video,
    isEdited: false,
  );

  Future<void> pumpAction(WidgetTester tester, Set<BaseAsset> selection) => tester.pumpTestWidget(
    context,
    const ActionIconButton(action: OpenInExternalPlayerAction(source: .timeline)),
    overrides: [
      ...context.selected(selection),
      externalPlayerRepositoryProvider.overrideWithValue(externalPlayer),
      toastServiceProvider.overrideWithValue(context.service.toast),
    ],
  );

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const .new(milliseconds: 300));
  }

  void stubRemote(BaseAsset asset, Future<ExternalPlayerResult> Function(Completer<void> cancel) answer) {
    when(
      () => externalPlayer.openRemote(
        asset,
        cancelCompleter: any(named: 'cancelCompleter'),
        onDownloadProgress: any(named: 'onDownloadProgress'),
      ),
    ).thenAnswer((invocation) => answer(invocation.namedArguments[#cancelCompleter] as Completer<void>));
  }

  void stubStream(BaseAsset asset, ExternalPlayerResult result) {
    when(() => externalPlayer.openStream(asset, original: any(named: 'original'))).thenAnswer((_) async => result);
  }

  void verifyNeverDownloaded(BaseAsset asset) => verifyNever(
    () => externalPlayer.openRemote(
      asset,
      cancelCompleter: any(named: 'cancelCompleter'),
      onDownloadProgress: any(named: 'onDownloadProgress'),
    ),
  );

  group('OpenInExternalPlayerAction', () {
    testWidgets('is offered for a single video', (tester) async {
      await pumpAction(tester, {RemoteAssetFactory.create(type: .video)});

      expect(find.byType(ImmichIconButton), findsOneWidget);
    });

    testWidgets('is hidden for an image', (tester) async {
      await pumpAction(tester, {RemoteAssetFactory.create()});

      expect(find.byType(ImmichIconButton), findsNothing);
    });

    testWidgets('is hidden when more than one asset is selected', (tester) async {
      await pumpAction(tester, {RemoteAssetFactory.create(type: .video), RemoteAssetFactory.create(type: .video)});

      expect(find.byType(ImmichIconButton), findsNothing);
    });

    testWidgets('opens a video of the device without downloading it', (tester) async {
      final asset = deviceVideo();
      when(() => externalPlayer.isOnDevice(asset)).thenReturn(true);
      when(() => externalPlayer.openOnDevice(asset)).thenAnswer((_) async => ExternalPlayerResult.opened);

      await pumpAction(tester, {asset});
      await tester.tap(find.byType(ImmichIconButton));
      await settle(tester);

      verify(() => externalPlayer.openOnDevice(asset)).called(1);
      expect(find.byType(AlertDialog), findsNothing);
      verifyNever(() => context.service.toast.error(any()));
    });

    testWidgets('streams a video that is only on the server, without a download', (tester) async {
      final asset = RemoteAssetFactory.create(type: .video);
      when(() => externalPlayer.isOnDevice(asset)).thenReturn(false);
      stubStream(asset, ExternalPlayerResult.opened);

      await pumpAction(tester, {asset});
      await tester.tap(find.byType(ImmichIconButton));
      await settle(tester);

      verify(() => externalPlayer.openStream(asset, original: false)).called(1);
      verifyNeverDownloaded(asset);
      expect(find.byType(AlertDialog), findsNothing);
      verifyNever(() => context.service.toast.error(any()));
    });

    testWidgets('streams the server copy when the file is gone from the device', (tester) async {
      final asset = deviceVideo(remoteId: 'remote-1');
      when(() => externalPlayer.isOnDevice(asset)).thenReturn(true);
      when(() => externalPlayer.openOnDevice(asset)).thenAnswer((_) async => ExternalPlayerResult.notFound);
      stubStream(asset, ExternalPlayerResult.opened);

      await pumpAction(tester, {asset});
      await tester.tap(find.byType(ImmichIconButton));
      await settle(tester);

      verify(() => externalPlayer.openStream(asset, original: any(named: 'original'))).called(1);
    });

    testWidgets('downloads the video behind a progress dialog when the server cannot stream it', (tester) async {
      final asset = RemoteAssetFactory.create(type: .video);
      final download = Completer<ExternalPlayerResult>();
      when(() => externalPlayer.isOnDevice(asset)).thenReturn(false);
      stubStream(asset, ExternalPlayerResult.unsupported);
      stubRemote(asset, (_) => download.future);

      await pumpAction(tester, {asset});
      await tester.tap(find.byType(ImmichIconButton));
      await settle(tester);

      expect(find.byType(AlertDialog), findsOneWidget);

      download.complete(ExternalPlayerResult.opened);
      await settle(tester);

      expect(find.byType(AlertDialog), findsNothing);
      verifyNever(() => context.service.toast.error(any()));
    });

    testWidgets('the secondary action downloads the video instead of streaming it', (tester) async {
      final asset = RemoteAssetFactory.create(type: .video);
      when(() => externalPlayer.isOnDevice(asset)).thenReturn(false);
      stubRemote(asset, (_) async => ExternalPlayerResult.opened);

      await pumpAction(tester, {asset});
      await tester.longPress(find.byType(ImmichIconButton));
      await settle(tester);

      verifyNever(() => externalPlayer.openStream(asset, original: any(named: 'original')));
      verify(
        () => externalPlayer.openRemote(
          asset,
          cancelCompleter: any(named: 'cancelCompleter'),
          onDownloadProgress: any(named: 'onDownloadProgress'),
        ),
      ).called(1);
    });

    testWidgets('cancels the download when the dialog is closed', (tester) async {
      final asset = RemoteAssetFactory.create(type: .video);
      late Completer<void> cancel;
      when(() => externalPlayer.isOnDevice(asset)).thenReturn(false);
      stubRemote(asset, (cancelCompleter) {
        cancel = cancelCompleter;
        return cancelCompleter.future.then((_) => ExternalPlayerResult.cancelled);
      });

      await pumpAction(tester, {asset});
      await tester.longPress(find.byType(ImmichIconButton));
      await settle(tester);
      await tester.tap(find.byType(TextButton));
      await settle(tester);

      expect(cancel.isCompleted, isTrue);
      expect(find.byType(AlertDialog), findsNothing);
      verifyNever(() => context.service.toast.error(any()));
    });

    testWidgets('reports a stream that could not be opened', (tester) async {
      final asset = RemoteAssetFactory.create(type: .video);
      when(() => externalPlayer.isOnDevice(asset)).thenReturn(false);
      stubStream(asset, ExternalPlayerResult.failed);

      await pumpAction(tester, {asset});
      await tester.tap(find.byType(ImmichIconButton));
      await settle(tester);

      verifyNeverDownloaded(asset);
      verify(() => context.service.toast.error(any())).called(1);
    });

    testWidgets('tells the user when no app can play the video', (tester) async {
      final asset = deviceVideo();
      when(() => externalPlayer.isOnDevice(asset)).thenReturn(true);
      when(() => externalPlayer.openOnDevice(asset)).thenAnswer((_) async => ExternalPlayerResult.noPlayer);

      await pumpAction(tester, {asset});
      await tester.tap(find.byType(ImmichIconButton));
      await settle(tester);

      verify(() => context.service.toast.error(any())).called(1);
    });
  });
}
