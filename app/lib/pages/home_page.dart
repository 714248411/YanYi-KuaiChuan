import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:localsend_app/web_helper/chat_drop.dart';
import 'package:flutter/material.dart';
import 'package:localsend_app/config/init.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/pages/home_page_controller.dart';
import 'package:localsend_app/pages/tabs/receive_tab.dart';
import 'package:localsend_app/pages/tabs/send_tab.dart';
import 'package:localsend_app/pages/tabs/settings_tab.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:localsend_app/widget/responsive_builder.dart';
import 'package:localsend_app/web_helper/panel.dart' show PhoneList;
import 'package:refena_flutter/refena_flutter.dart';

enum HomeTab {
  receive(Icons.wifi),
  send(Icons.send),
  settings(Icons.settings)
  ;

  const HomeTab(this.icon);

  final IconData icon;

  String get label {
    switch (this) {
      case HomeTab.receive:
        return t.receiveTab.title;
      case HomeTab.send:
        return '对话';
      case HomeTab.settings:
        return t.settingsTab.title;
    }
  }
}

class HomePage extends StatefulWidget {
  final HomeTab initialTab;

  /// It is important for the initializing step
  /// because the first init clears the cache
  final bool appStart;

  const HomePage({
    required this.initialTab,
    required this.appStart,
    super.key,
  });

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with Refena {
  bool _dragAndDropIndicator = false;

  @override
  void initState() {
    super.initState();

    ensureRef((ref) async {
      ref.redux(homePageControllerProvider).dispatch(ChangeTabAction(widget.initialTab));
      await postInit(context, ref, widget.appStart);
    });
  }

  @override
  Widget build(BuildContext context) {
    Translations.of(context); // rebuild on locale change
    final vm = context.watch(homePageControllerProvider);

    final alias = context.watch(settingsProvider.select((state) => state.alias));
    final name = Tooltip(
      message: alias,
      child: Text(alias, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center, style: Theme.of(context).textTheme.labelSmall),
    );

    return DropTarget(
      enable: ModalRoute.isCurrentOf(context) != false,
      onDragEntered: (_) {
        if (Platform.isWindows && vm.currentTab == HomeTab.send) return;
        setState(() {
          _dragAndDropIndicator = true;
        });
      },
      onDragExited: (_) {
        setState(() {
          _dragAndDropIndicator = false;
        });
      },
      onDragDone: (event) async {
        if (Platform.isWindows && chatAtDropPosition(context, event.globalPosition) != null) return;
        // the drop may contain a mix of files and directories
        final droppedDirectories = event.files.where((file) => Directory(file.path).existsSync()).toList();
        final droppedFiles = event.files.where((file) => !Directory(file.path).existsSync()).toList();

        for (final directory in droppedDirectories) {
          await ref.redux(selectedSendingFilesProvider).dispatchAsync(AddDirectoryAction(directory.path));
        }

        if (droppedFiles.isNotEmpty) {
          await ref
              .redux(selectedSendingFilesProvider)
              .dispatchAsync(
                AddFilesAction(
                  files: droppedFiles,
                  converter: CrossFileConverters.convertXFile,
                ),
              );
        }
        vm.changeTab(HomeTab.send);
      },
      child: ResponsiveBuilder(
        builder: (sizingInformation) {
          final phone = Platform.isAndroid;
          final compact = phone || sizingInformation.isMobile;
          final tabs = phone ? [HomeTab.send, HomeTab.receive, HomeTab.settings] : [HomeTab.settings, HomeTab.send, HomeTab.receive];
          return Scaffold(
            body: Row(
              children: [
                if (!compact)
                  ColoredBox(
                    color: Theme.of(context).cardColorWithElevation,
                    child: SafeArea(
                      child: SizedBox(
                        width: Platform.isWindows ? 54 : 76,
                        child: Column(
                          children: [
                            const SizedBox(height: 12),
                            for (final tab in [HomeTab.send, HomeTab.receive, HomeTab.settings]) ...[
                              if (tab == HomeTab.settings) ...[
                                if (Platform.isWindows)
                                  Expanded(
                                    child: Align(
                                      alignment: Alignment.bottomCenter,
                                      child: Tooltip(
                                        message: alias,
                                        child: Text(
                                          alias.characters.join('\n'),
                                          textAlign: TextAlign.center,
                                          overflow: TextOverflow.ellipsis,
                                          style: Theme.of(context).textTheme.labelSmall,
                                        ),
                                      ),
                                    ),
                                  )
                                else
                                  const Spacer(),
                                if (Platform.isWindows) const SizedBox(height: 6),
                              ],
                              TextButton(
                                onPressed: () => vm.changeTab(tab),
                                style: TextButton.styleFrom(
                                  padding: Platform.isWindows ? const EdgeInsets.symmetric(horizontal: 2, vertical: 4) : null,
                                  backgroundColor: vm.currentTab == tab ? Theme.of(context).colorScheme.secondaryContainer : null,
                                ),
                                child: Column(children: [Icon(tab.icon), Text(tab.label)]),
                              ),
                            ],
                            if (!Platform.isWindows) Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: name),
                            const SizedBox(height: 8),
                          ],
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: SafeArea(
                    left: sizingInformation.isMobile,
                    child: Stack(
                      children: [
                        PageView(
                          controller: vm.controller,
                          physics: const NeverScrollableScrollPhysics(),
                          children: [
                            if (phone) const SendTab(phoneList: PhoneList.contacts) else const ReceiveTab(),
                            if (phone) const SendTab(phoneList: PhoneList.chats) else const SendTab(),
                            const SettingsTab(),
                          ],
                        ),
                        if (_dragAndDropIndicator)
                          Container(
                            width: double.infinity,
                            decoration: BoxDecoration(
                              color: Theme.of(context).scaffoldBackgroundColor,
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const Icon(Icons.file_download, size: 128),
                                const SizedBox(height: 30),
                                Text(t.sendTab.placeItems, style: Theme.of(context).textTheme.titleLarge),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            bottomNavigationBar: compact
                ? SafeArea(
                    top: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        MediaQuery.removePadding(
                          context: context,
                          removeBottom: true,
                          child: NavigationBar(
                            selectedIndex: tabs.indexOf(vm.currentTab),
                            onDestinationSelected: (index) => vm.changeTab(tabs[index]),
                            height: phone ? 58 : null,
                            indicatorColor: phone ? Colors.transparent : null,
                            destinations: tabs.map((tab) {
                              if (phone && tab == HomeTab.receive)
                                return const NavigationDestination(icon: Icon(Icons.contacts_outlined), label: '通讯录');
                              if (phone && tab == HomeTab.send) return const NavigationDestination(icon: Icon(Icons.send), label: '会话');
                              return NavigationDestination(icon: Icon(tab.icon), label: tab.label);
                            }).toList(),
                          ),
                        ),
                        Row(
                          children: [
                            if (phone) const Spacer(flex: 2),
                            Expanded(
                              child: Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: name),
                            ),
                            if (!phone) const Spacer(flex: 2),
                          ],
                        ),
                        const SizedBox(height: 4),
                      ],
                    ),
                  )
                : null,
          );
        },
      ),
    );
  }
}
