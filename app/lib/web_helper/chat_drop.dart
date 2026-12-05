import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:localsend_app/web_helper/mailbox.dart';
import 'package:localsend_app/web_helper/service.dart';

BrowserPeer? chatAtDropPosition(BuildContext context, Offset position) {
  final hit = HitTestResult();
  WidgetsBinding.instance.hitTestInView(hit, position, View.of(context).viewId);
  for (final entry in hit.path) {
    final target = entry.target;
    if (target is RenderMetaData && target.metaData is BrowserPeer) return target.metaData as BrowserPeer;
  }
  return null;
}

class ChatDropArea extends StatefulWidget {
  final BrowserPeer peer;
  final ValueChanged<BrowserPeer>? onQueued;
  final Widget child;
  const ChatDropArea({required this.peer, required this.child, this.onQueued, super.key});

  @override
  State<ChatDropArea> createState() => _ChatDropAreaState();
}

class _ChatDropAreaState extends State<ChatDropArea> {
  bool hover = false;

  void showHover(bool value) {
    if (mounted && hover != value) setState(() => hover = value);
  }

  @override
  Widget build(BuildContext context) {
    if (!Platform.isWindows) return widget.child;
    return MetaData(
      metaData: widget.peer,
      behavior: HitTestBehavior.opaque,
      child: DropTarget(
        enable: ModalRoute.isCurrentOf(context) != false,
        onDragEntered: (e) => showHover(identical(chatAtDropPosition(context, e.globalPosition), widget.peer)),
        onDragUpdated: (e) => showHover(identical(chatAtDropPosition(context, e.globalPosition), widget.peer)),
        onDragExited: (_) => showHover(false),
        onDragDone: (e) async {
          final peer = widget.peer;
          final onQueued = widget.onQueued;
          if (!identical(chatAtDropPosition(context, e.globalPosition), peer) || e.files.isEmpty) return;
          final messenger = ScaffoldMessenger.of(context);
          final paths = e.files.map((file) => file.path).toList();
          try {
            await mailHelper.queueDrop(peer, paths);
            onQueued?.call(peer);
            if (messenger.mounted) messenger.showSnackBar(SnackBar(content: Text('已加入与 ${peer.name} 的对话')));
          } catch (error) {
            if (messenger.mounted) messenger.showSnackBar(SnackBar(content: Text('拖放发送失败：$error')));
          }
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            if (hover)
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface.withValues(alpha: .93),
                    border: Border.all(color: Theme.of(context).colorScheme.primary, width: 2),
                  ),
                  child: Center(child: Text('松开发送给 ${widget.peer.name}', style: Theme.of(context).textTheme.titleMedium)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
