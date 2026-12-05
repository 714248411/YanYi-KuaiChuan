import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/web_helper/mailbox.dart';
import 'package:localsend_app/web_helper/service.dart';
import 'package:localsend_isolates/model/device.dart';

void main() {
  test('Repeated LAN discovery updates the contact address and keeps its conversation', () {
    final first = Device.empty.copyWith(fingerprint: 'phone', alias: '我的手机', ip: '192.168.1.8', port: 53317);
    expect(rememberDevice(first), isTrue);
    final contact = mailHelper.peers['native:phone']!;
    contact.items.add(BrowserItem('历史消息', null, true));
    expect(rememberDevice(first), isFalse);
    expect(rememberDevice(first.copyWith(ip: '192.168.2.9')), isTrue);
    expect(mailHelper.peers.values.single, same(contact));
    expect(contact.visibleItems.single.name, '历史消息');
    expect(mailHelper.nativeAddresses['native:phone']!['ip'], '192.168.2.9');
  });
}
