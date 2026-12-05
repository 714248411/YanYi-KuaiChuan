import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_isolates/rust/api/model.dart' as rust;
import 'package:localsend_isolates/util/rust.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:localsend_app/web_helper/chat_drop.dart';

import 'package:file_picker/file_picker.dart' show FilePicker;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/web_helper/mailbox.dart';
import 'package:localsend_app/web_helper/service.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:localsend_app/web_helper/chat_attachment.dart';
import 'package:refena_flutter/refena_flutter.dart';

final _nativeBusy = <String>{};
final _deferredUntilOffline = <String>{};
final _nativeOnline = mailHelper.onlineNativeKeys;
bool _probing = false;
List<Device> _discovered = [];

Timer? _worker;
Future<bool> _isReachable(Ref ref, Device target) async {
  if (target.ip == null) return false;
  final local = ref.read(deviceFullInfoProvider);
  if (local.port <= 0) return false;
  try {
    final result = await ref
        .read(httpProvider)
        .pinnedTo(target.fingerprint)
        .register(
          protocol: target.https ? rust.ProtocolType.https : rust.ProtocolType.http,
          ip: target.ip!,
          port: target.port,
          payload: rust.RegisterDto(
            alias: local.alias,
            version: local.version,
            deviceModel: local.deviceModel,
            deviceType: local.deviceType.toRust(),
            token: local.fingerprint,
            port: local.port,
            protocol: local.https ? rust.ProtocolType.https : rust.ProtocolType.http,
            hasWebInterface: local.download,
          ),
        )
        .timeout(const Duration(seconds: 5));
    return result.body.token == target.fingerprint;
  } catch (_) {
    return false;
  }
}

Future<bool> refreshNativePeer(Ref ref, String key) async {
  final saved = mailHelper.nativeAddresses[key];
  if (saved == null) return false;
  final found = await _refreshPeer(ref, MapEntry(key, saved));
  mailRevision.value++;
  return found;
}

Future<bool> _refreshPeer(Ref ref, MapEntry<String, Map<String, dynamic>> e) async {
  if (e.value['ip'] == null) return false;
  final saved = DeviceMapper.fromJson({...e.value, 'channels': []});
  final names = <String>{saved.alias, ...List<String>.from(e.value['aliases'] ?? [])};
  final candidates = [
    for (final d in _discovered.where((d) => d.fingerprint == saved.fingerprint && d.ip != null)) endpoint(d.toJson()),
    endpoint(e.value),
    ...List<Map<String, dynamic>>.from(e.value['routes'] ?? []),
    for (final d in _discovered.where((d) => d.ip != null && names.contains(d.alias) && d.deviceModel == saved.deviceModel && d.https))
      endpoint(d.toJson()),
  ];
  Device? device;
  final tried = <String>{};
  for (final r in candidates) {
    if (!tried.add('${r['ip']}:${r['port']}:${r['https']}') || (saved.https && r['https'] != true)) continue;
    final candidate = saved.copyWith(
      ip: r['ip'],
      port: r['port'],
      https: r['https'],
      channels: [HttpChannel(host: r['ip'], port: r['port'], https: r['https'])],
    );
    if (await _isReachable(ref, candidate)) {
      device = candidate;
      break;
    }
  }
  final peer = mailHelper.peers[e.key]!;
  if (device == null) {
    _nativeOnline.remove(e.key);
    _deferredUntilOffline.remove(e.key);
    return false;
  }
  if (identical(mailHelper.nativeAddresses[e.key], e.value) && (device.ip != saved.ip || device.port != saved.port || device.https != saved.https)) {
    if (rememberDevice(device)) mailHelper.persist();
  }
  _nativeOnline.add(e.key);
  if (!_deferredUntilOffline.contains(e.key) && peer.items.any((i) => !i.fromBrowser && !i.delivered) && _nativeBusy.add(e.key)) {
    unawaited(_deliverNative(ref, device, e.key, peer));
  }
  return true;
}

Future<void> _checkDevices(Ref ref) async {
  if (_probing || mailHelper.store == null) return;
  _probing = true;
  try {
    final entries = mailHelper.nativeAddresses.entries.toList();
    for (var offset = 0; offset < entries.length; offset += 6) {
      await Future.wait(
        entries.skip(offset).take(6).map((e) async {
          await _refreshPeer(ref, e);
        }),
      );
    }
  } finally {
    _probing = false;
    mailRevision.value++;
  }
}

Future<void> _deliverNative(Ref ref, Device device, String key, BrowserPeer peer) async {
  try {
    for (final item in peer.items.where((i) => !i.fromBrowser && !i.delivered).toList()) {
      final bytes = item.path == null ? utf8.encode(item.name) : null;
      final file = CrossFile(
        name: bytes == null ? item.name : '消息-${item.id.substring(0, 8)}.txt',
        fileType: FileType.other,
        size: bytes?.length ?? await File(item.path!).length(),
        path: item.path,
        bytes: bytes,
        asset: null,
        thumbnail: null,
        lastModified: null,
        lastAccessed: null,
      );
      final sender = ref.notifier(sendProvider);
      final sid = 'offline-${item.id}';
      try {
        await sender.startSession(
          target: device,
          files: [file],
          background: true,
          queueSessionId: sid,
          onDelivered: () => mailHelper.acknowledge(item),
        );
        if (!item.delivered) {
          final status = ref.read(sendProvider)[sid]?.status;
          if (status == SessionStatus.declined ||
              status == SessionStatus.canceledByReceiver ||
              status == SessionStatus.canceledBySender ||
              status == SessionStatus.tooManyAttempts) {
            _deferredUntilOffline.add(key);
          }
          break;
        }
      } finally {
        if (ref.read(sendProvider).containsKey(sid)) sender.closeSession(sid);
      }
    }
  } catch (e) {
    debugPrint('Offline delivery deferred: $e');
  } finally {
    _nativeBusy.remove(key);
  }
}

enum PhoneList { chats, contacts, group }

class BrowserPanel extends StatefulWidget {
  final PhoneList? phoneList;
  final List<String> ips;
  final Map<String, String> modelsByIp;
  final void Function(BrowserPeer) open;
  final Iterable<Device> devices;
  const BrowserPanel(this.ips, this.modelsByIp, this.devices, this.open, {this.phoneList, super.key});
  @override
  State<BrowserPanel> createState() => _BrowserPanelState();
}

class _BrowserPanelState extends State<BrowserPanel> {
  Timer? _timer;
  String? error;
  String query = '';
  @override
  void initState() {
    super.initState();
    unawaited(_start());
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _start() async {
    try {
      await startMail();
      if (!mounted) return;
      _remember();
      final ref = context.ref;
      _worker ??= Timer.periodic(const Duration(seconds: 10), (_) => unawaited(_checkDevices(ref)));
      unawaited(_checkDevices(ref));
      setState(() => error = null);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  void _remember() {
    if (mailHelper.port == null) return;
    var dirty = false;
    final previous = _discovered;
    _discovered = widget.devices.where((d) => d.ip != null && d.fingerprint.isNotEmpty).toList();
    networkName?.preferred = widget.ips;
    for (final d in _discovered) {
      if (previous.any(
        (p) =>
            p.fingerprint == d.fingerprint &&
            p.ip == d.ip &&
            p.port == d.port &&
            p.https == d.https &&
            p.alias == d.alias &&
            p.deviceModel == d.deviceModel,
      ))
        continue;
      if (rememberDevice(d)) dirty = true;
    }
    if (dirty) {
      mailHelper.persist();
      mailRevision.value++;
    }
  }

  @override
  void didUpdateWidget(covariant BrowserPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final networkChanged = widget.ips.isNotEmpty && widget.ips.join('|') != oldWidget.ips.join('|');
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _remember();
      if (networkChanged) {
        context.ref.redux(nearbyDevicesProvider).dispatch(StartMulticastScan());
        unawaited(networkName?.refresh());
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Widget chatEntry(BrowserPeer peer, Widget tile) => ChatAttachmentMenu(
    deleteLabel: identical(peer, mailHelper.group) ? '清空群聊记录' : '删除会话',
    onDelete: () => mailHelper.deleteHistory(peer),
    child: tile,
  );

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: mailRevision,
    builder: (context, _, child) {
      mailHelper.modelsByIp = widget.modelsByIp;
      if (widget.phoneList case final mode?) {
        if (mode == PhoneList.group) return Conversation(mailHelper.group);
        final contacts = mode == PhoneList.contacts;
        final latest = contacts ? null : mailHelper.groupLines().lastOrNull;
        final rows = mailHelper.peers.entries
            .where((e) => contacts ? e.value.name.toLowerCase().contains(query.toLowerCase()) : e.value.visibleItems.isNotEmpty)
            .toList();
        rows.sort(
          (a, b) =>
              contacts ? a.value.name.compareTo(b.value.name) : (b.value.visibleItems.last.time ?? 0).compareTo(a.value.visibleItems.last.time ?? 0),
        );
        return Column(
          children: [
            if (!contacts)
              chatEntry(
                mailHelper.group,
                ListTile(
                  leading: const CircleAvatar(child: Icon(Icons.groups)),
                  title: Text(mailHelper.group.name),
                  subtitle: Text(
                    latest == null ? '向局域网内的在线设备群发' : '${latest.author}：${latest.item.path == null ? '' : '[文件] '}${latest.item.name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => widget.open(mailHelper.group),
                ),
              ),
            if (contacts)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  onChanged: (v) => setState(() => query = v.trim()),
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '搜索联系人'),
                ),
              ),
            if (error != null) TextButton(onPressed: _start, child: const Text('连接服务启动失败，点此重试')),
            Expanded(
              child: rows.isEmpty
                  ? Center(child: Text(contacts ? (query.isEmpty ? '等待设备连接' : '没有找到联系人') : '暂无消息，可在通讯录中选择联系人开始会话'))
                  : ListView.separated(
                      itemCount: rows.length,
                      separatorBuilder: (_, _) => const Divider(height: 1, indent: 72),
                      itemBuilder: (context, i) {
                        final entry = rows[i];
                        final p = entry.value;
                        final native = entry.key.startsWith('native:');
                        final online = native ? _nativeOnline.contains(entry.key) : p.online;
                        final item = p.visibleItems.lastOrNull;
                        final tile = ListTile(
                          leading: CircleAvatar(child: Icon(native ? Icons.devices : Icons.computer)),
                          title: Text(p.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                            contacts ? (online ? '在线' : '离线') : (item?.path == null ? item!.name : '[文件] ${item!.name}'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: !contacts && item?.time != null
                              ? Text(TimeOfDay.fromDateTime(DateTime.fromMillisecondsSinceEpoch(item!.time!)).format(context))
                              : null,
                          onTap: () => widget.open(p),
                        );
                        return contacts ? tile : chatEntry(p, tile);
                      },
                    ),
            ),
          ],
        );
      }
      return Card(
        margin: Platform.isWindows ? const EdgeInsets.symmetric(horizontal: 4, vertical: 8) : const EdgeInsets.all(12),
        child: Padding(
          padding: Platform.isWindows ? const EdgeInsets.symmetric(horizontal: 8, vertical: 10) : const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              chatEntry(
                mailHelper.group,
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.groups),
                  title: const Text('局域网群聊'),
                  onTap: () => widget.open(mailHelper.group),
                ),
              ),
              if (error != null) TextButton(onPressed: _start, child: const Text('连接服务启动失败，点此重试')),
              if (mailHelper.peers.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 12), child: Text('等待设备连接')),
              if (mailHelper.nativeAddresses.isNotEmpty) ...[
                for (final key in mailHelper.nativeAddresses.keys.where((k) => mailHelper.peers[k]!.listed))
                  chatEntry(
                    mailHelper.peers[key]!,
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.devices),
                      title: Text(mailHelper.peers[key]!.model),
                      subtitle: Text(
                        '${_nativeOnline.contains(key) ? "在线" : "离线"} · 待投递 ${mailHelper.peers[key]!.items.where((i) => !i.fromBrowser && !i.delivered).length}',
                      ),
                      onTap: () => widget.open(mailHelper.peers[key]!),
                    ),
                  ),
              ],
              for (final peer in mailHelper.peers.entries.where((e) => !e.key.startsWith('native:') && e.value.listed).map((e) => e.value))
                chatEntry(
                  peer,
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.computer),
                    title: Text(peer.name),
                    subtitle: Text(peer.online ? '在线' : '离线'),
                    onTap: () => widget.open(peer),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class Conversation extends StatefulWidget {
  final BrowserPeer peer;
  const Conversation(this.peer, {super.key});
  @override
  State<Conversation> createState() => _ConversationState();
}

class _ConversationState extends State<Conversation> {
  final input = TextEditingController();
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> pick() async {
    try {
      final result = await FilePicker.pickFiles(allowMultiple: true);
      if (result == null) return;
      for (final file in result.files) {
        if (file.path == null || !await File(file.path!).exists()) throw const FileSystemException('无法读取文件');
        await mailHelper.queueFile(widget.peer, file.name, file.path!);
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('文件选择失败：$e')));
    } finally {
      mailRevision.value++;
    }
  }

  void send() {
    final value = input.text.trim();
    if (value.isEmpty) return;
    try {
      mailHelper.append(widget.peer, BrowserItem(value, null, false));
    } catch (e) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('保存待发送消息失败：$e')));
      return;
    }
    input.clear();
    mailRevision.value++;
  }

  @override
  Widget build(BuildContext context) => ChatDropArea(
    peer: widget.peer,
    onQueued: (peer) {
      if (!mounted) return;
      final entry = mailHelper.peers.entries.where((e) => identical(e.value, peer) && e.key.startsWith('native:')).firstOrNull;
      if (entry != null) unawaited(refreshNativePeer(context.ref, entry.key));
    },
    child: Scaffold(
      backgroundColor: Platform.isAndroid ? Theme.of(context).colorScheme.surfaceContainerLow : null,
      appBar: AppBar(
        title: identical(widget.peer, mailHelper.group)
            ? ValueListenableBuilder<int>(
                valueListenable: mailRevision,
                builder: (context, _, child) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.peer.name),
                    Text('群发给当前在线的 ${mailHelper.groupMembers.length} 台设备', style: Theme.of(context).textTheme.labelSmall),
                  ],
                ),
              )
            : Text(widget.peer.name),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ValueListenableBuilder<int>(
                valueListenable: mailRevision,
                builder: (context, _, child) {
                  final lines = identical(widget.peer, mailHelper.group) ? mailHelper.groupLines() : null;
                  final messages = lines == null ? widget.peer.visibleItems.toList() : null;
                  final length = lines?.length ?? messages!.length;
                  if (length == 0 && lines != null) return const Center(child: Text('局域网收发的文字和文件会显示在这里'));
                  final mobile = Theme.of(context).platform == TargetPlatform.android;
                  final list = ListView.builder(
                    shrinkWrap: mobile,
                    reverse: true,
                    itemCount: length,
                    itemBuilder: (context, i) {
                      final line = lines?[length - 1 - i];
                      final item = line?.item ?? messages![length - 1 - i];
                      return Align(
                        alignment: item.fromBrowser ? Alignment.centerLeft : Alignment.centerRight,
                        child: ChatAttachmentMenu(
                          path: item.path,
                          allowFileDeletion: Platform.isWindows || (Platform.isAndroid && item.fromBrowser),
                          copyText: item.path == null ? item.name : null,
                          onDelete: () => mailHelper.deleteHistory(widget.peer, message: item),
                          child: Card(
                            elevation: Platform.isAndroid ? 0 : null,
                            color: Platform.isAndroid
                                ? item.fromBrowser
                                      ? Theme.of(context).colorScheme.surface
                                      : Theme.of(context).brightness == Brightness.dark
                                      ? const Color(0xff285536)
                                      : const Color(0xffb5ed91)
                                : null,
                            shape: Platform.isAndroid ? RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)) : null,
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (line != null) Text(line.author, style: Theme.of(context).textTheme.labelMedium),
                                  if (item.time != null)
                                    Text(
                                      MaterialLocalizations.of(context).formatShortDate(DateTime.fromMillisecondsSinceEpoch(item.time!)) +
                                          ' ' +
                                          TimeOfDay.fromDateTime(DateTime.fromMillisecondsSinceEpoch(item.time!)).format(context),
                                      style: Theme.of(context).textTheme.labelSmall,
                                    ),
                                  if (!item.fromBrowser)
                                    Text(
                                      line != null && item.groupId != null
                                          ? '已接收 ${line.received}/${line.recipients}'
                                          : item.delivered
                                          ? '已接收'
                                          : '待投递',
                                      style: Theme.of(context).textTheme.labelSmall,
                                    ),
                                  item.path == null
                                      ? Text(item.name)
                                      : TextButton.icon(
                                          icon: const Icon(Icons.insert_drive_file),
                                          label: Text(item.name),
                                          onPressed: () => openChatAttachment(context, item.path!),
                                        ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  );
                  return mobile ? Align(alignment: Alignment.topCenter, child: list) : list;
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  IconButton(tooltip: '发送文件', onPressed: pick, icon: const Icon(Icons.attach_file)),
                  Expanded(
                    child: TextField(
                      controller: input,
                      maxLength: 4000,
                      decoration: const InputDecoration(hintText: '输入消息', counterText: ''),
                      onSubmitted: (_) => send(),
                    ),
                  ),
                  IconButton(tooltip: '发送', onPressed: send, icon: const Icon(Icons.arrow_upward)),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class ConversationHome extends StatelessWidget {
  const ConversationHome({super.key});
  @override
  Widget build(BuildContext context) => Conversation(mailHelper.group);
}

class BrowserAccess extends StatelessWidget {
  final List<String> ips;
  const BrowserAccess(this.ips, {super.key});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: mailRevision,
    builder: (context, _, child) {
      final links = ips
          .where((ip) => InternetAddress.tryParse(ip)?.type == InternetAddressType.IPv4 && !ip.startsWith('127.'))
          .map((ip) => 'http://$ip:${mailHelper.port}/#${mailHelper.invite}');
      return ExpansionTile(
        title: const Text('网页链接接收'),
        leading: const Icon(Icons.link),
        children: [
          if (links.isEmpty || mailHelper.port == null)
            const Text('正在等待局域网连接…')
          else
            for (final link in [if (networkName?.active == true) 'http://${networkName!.host}:${mailHelper.port}/#${mailHelper.invite}', ...links])
              ListTile(
                subtitle: Text(link.contains('.local:') ? '固定局域网链接' : '当前网络地址'),
                title: SelectableText(link),
                trailing: IconButton(
                  tooltip: '复制链接',
                  icon: const Icon(Icons.copy),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: link));
                    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('链接已复制')));
                  },
                ),
              ),
        ],
      );
    },
  );
}
