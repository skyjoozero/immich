import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/platform_extensions.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/infrastructure/repositories/external_player.repository.dart';
import 'package:immich_mobile/presentation/actions/action.dart';
import 'package:immich_mobile/providers/asset_viewer/video_player_provider.dart';
import 'package:immich_mobile/providers/cast.provider.dart';
import 'package:immich_mobile/providers/infrastructure/external_player.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/infrastructure/toast.provider.dart';
import 'package:immich_mobile/providers/routes.provider.dart';

// Only a single video can be handed over to a player
final _stateProvider = Provider.family.autoDispose<BaseAsset?, ActionSource>((ref, source) {
  final assets = ref.watch(assetsActionProvider(source));
  if (assets.length != 1) {
    return null;
  }

  final asset = assets.first;
  return asset.isVideo ? asset : null;
}, dependencies: [assetsActionProvider]);

/// Plays a video in the video player app of the device instead of the in-app player.
///
/// A video that is on the device opens at once. A video that is only on the server is streamed
/// to the player, see [ExternalPlayerRepository.openStream]. The secondary action downloads it
/// first instead, for a player or a connection that does not cope with the stream.
class OpenInExternalPlayerAction extends AssetActionBuilder {
  const OpenInExternalPlayerAction({required super.source});

  @override
  ActionItem? create(BuildContext context, WidgetRef ref) {
    final asset = ref.watch(_stateProvider(source));
    final isInLockedView = ref.watch(inLockedViewProvider);
    final isCasting = ref.watch(castProvider.select((state) => state.isCasting));
    if (asset == null || !CurrentPlatform.isAndroid || isInLockedView || isCasting) {
      return null;
    }

    return .new(
      icon: Icons.open_in_new_rounded,
      label: context.t.open_in_external_player,
      onAction: () => _open(context, ref, asset),
      onSecondaryAction: () => _open(context, ref, asset, download: true),
    );
  }

  Future<void> _open(BuildContext context, WidgetRef ref, BaseAsset asset, {bool download = false}) async {
    // Everything is resolved up front: when triggered from a menu, the menu and with it
    // this context are gone before a download ends.
    final navigator = Navigator.of(context);
    final repository = ref.read(externalPlayerRepositoryProvider);
    final toastService = ref.read(toastServiceProvider);
    final streamOriginal = ref.read(appConfigProvider).viewer.loadOriginalVideo;
    // Only present while the viewer shows the video
    final videoPlayerRef = videoPlayerProvider(asset.id);
    final videoPlayer = ref.exists(videoPlayerRef) ? ref.read(videoPlayerRef.notifier) : null;
    final noPlayerMessage = context.t.open_in_external_player_no_app;
    final downloadFailedMessage = context.t.download_failed;
    final errorMessage = context.t.scaffold_body_error_occurred;

    void report(ExternalPlayerResult result, {required String failedMessage}) {
      final message = switch (result) {
        .opened || .cancelled => null,
        .noPlayer => noPlayerMessage,
        .notFound || .unsupported => errorMessage,
        .failed => failedMessage,
      };
      if (message != null) {
        unawaited(.value(toastService.error(message)));
      }
    }

    // Paused here rather than by the app going to the background, so that the in-app
    // player does not start again when the user comes back from the other player.
    await videoPlayer?.pause();

    if (repository.isOnDevice(asset)) {
      final result = await repository.openOnDevice(asset);
      // The file may have been removed from the device since the last sync
      if (result != ExternalPlayerResult.notFound || !asset.hasRemote) {
        report(result, failedMessage: errorMessage);
        return;
      }
    }

    if (!download) {
      final result = await repository.openStream(asset, original: streamOriginal);
      // Without range requests the video cannot be streamed, it is downloaded instead
      if (result != ExternalPlayerResult.unsupported) {
        report(result, failedMessage: errorMessage);
        return;
      }
    }

    // Not awaited, a menu that triggered the action would stay open for the whole download
    unawaited(
      _downloadAndOpen(
        navigator,
        repository,
        asset,
      ).then((result) => report(result, failedMessage: downloadFailedMessage)),
    );
  }

  Future<ExternalPlayerResult> _downloadAndOpen(
    NavigatorState navigator,
    ExternalPlayerRepository repository,
    BaseAsset asset,
  ) async {
    if (!navigator.mounted) {
      return ExternalPlayerResult.cancelled;
    }

    final cancelCompleter = Completer<void>();
    final progress = ValueNotifier<double?>(null);
    final dialog = DialogRoute<void>(
      context: navigator.context,
      barrierDismissible: false,
      builder: (_) => _DownloadDialog(progress: progress),
    );

    // Closing the dialog, with its button or the back button, cancels the download
    unawaited(
      navigator.push(dialog).then((_) {
        if (!cancelCompleter.isCompleted) {
          cancelCompleter.complete();
        }
      }),
    );

    try {
      return await repository.openRemote(
        asset,
        cancelCompleter: cancelCompleter,
        onDownloadProgress: (value) => progress.value = value,
      );
    } finally {
      if (dialog.isActive) {
        navigator.removeRoute(dialog);
      }
      progress.dispose();
    }
  }
}

class _DownloadDialog extends StatelessWidget {
  final ValueNotifier<double?> progress;

  const _DownloadDialog({required this.progress});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      content: Column(
        mainAxisSize: .min,
        children: [
          Container(margin: const .only(bottom: 12), child: Text(context.t.downloading_media)),
          SizedBox(
            width: 240,
            child: ValueListenableBuilder<double?>(
              valueListenable: progress,
              builder: (context, value, _) {
                final percent = value == null ? null : (value * 100).clamp(0, 100);
                return Column(
                  mainAxisSize: .min,
                  children: [
                    LinearProgressIndicator(value: value, minHeight: 8.0),
                    if (percent != null)
                      Container(margin: const .only(top: 8), child: Text('${percent.toStringAsFixed(0)}%')),
                  ],
                );
              },
            ),
          ),
        ],
      ),
      actions: [TextButton(onPressed: () => context.pop(), child: Text(context.t.cancel))],
    );
  }
}
