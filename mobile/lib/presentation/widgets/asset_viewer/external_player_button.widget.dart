import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/presentation/actions/open_in_external_player.action.dart';

/// Button of the video controls that plays the current video in the video player app of the device.
///
/// Takes the room of the end padding of the controls when the action is not offered.
class ExternalPlayerButton extends ConsumerStatefulWidget {
  const ExternalPlayerButton({super.key});

  @override
  ConsumerState<ExternalPlayerButton> createState() => _ExternalPlayerButtonState();
}

class _ExternalPlayerButtonState extends ConsumerState<ExternalPlayerButton> {
  static const _action = OpenInExternalPlayerAction(source: .viewer);
  static const List<Shadow> _shadows = [Shadow(color: Colors.black87, blurRadius: 6, offset: Offset(0, 1))];

  bool _running = false;

  Future<void> _run(FutureOr<void> Function() action) async {
    if (_running) {
      return;
    }

    _running = true;
    try {
      await action();
    } finally {
      _running = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = _action.create(context, ref);
    if (item == null) {
      return const SizedBox(width: 12);
    }

    return IconButton(
      iconSize: 24,
      padding: const EdgeInsets.all(12),
      constraints: const BoxConstraints(),
      tooltip: item.label,
      icon: Icon(item.icon, color: Colors.white, shadows: _shadows),
      onPressed: () => _run(item.onAction),
      onLongPress: switch (item.onSecondaryAction) {
        final onSecondaryAction? => () => _run(onSecondaryAction),
        null => null,
      },
    );
  }
}
