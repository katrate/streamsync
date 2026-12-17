import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:streamsync_app/services/invite_link_inbox.dart';

void main() {
  test('holds a link until the controller is bound', () async {
    final stream = StreamController<Uri>();
    final initial = Completer<Uri?>();
    final inbox = InviteLinkInbox([
      InviteLinkSource(links: stream.stream, initialLink: () => initial.future),
    ])..start();

    stream.add(Uri.parse('streamsync://join?code=ABC123'));
    await pumpEventQueue();

    final joined = <String>[];
    inbox.bind((code) async => joined.add(code));
    await pumpEventQueue();

    expect(joined, ['ABC123']);
    await inbox.dispose();
    await stream.close();
  });

  test('deduplicates the same cold-start link from two sources', () async {
    final stream = StreamController<Uri>();
    final initial = Completer<Uri?>();
    final inbox = InviteLinkInbox([
      InviteLinkSource(links: stream.stream, initialLink: () => initial.future),
    ])..start();

    final joined = <String>[];
    inbox.bind((code) async => joined.add(code));

    final link = Uri.parse('streamsync://join?code=ABC123');
    stream.add(link);
    initial.complete(link);
    await pumpEventQueue();

    expect(joined, ['ABC123']);
    await inbox.dispose();
    await stream.close();
  });

  test('allows the same room again after the dedupe window', () async {
    final stream = StreamController<Uri>();
    var now = DateTime(2026, 1, 1);
    final inbox = InviteLinkInbox([
      InviteLinkSource(links: stream.stream, initialLink: () async => null),
    ], clock: () => now)..start();

    final joined = <String>[];
    inbox.bind((code) async => joined.add(code));

    final link = Uri.parse('streamsync://join?code=ABC123');
    stream.add(link);
    await pumpEventQueue();
    stream.add(link);
    await pumpEventQueue();
    expect(joined, ['ABC123']);

    now = now.add(const Duration(seconds: 10));
    stream.add(link);
    await pumpEventQueue();
    expect(joined, ['ABC123', 'ABC123']);

    await inbox.dispose();
    await stream.close();
  });

  test('runs joins one at a time so leave/join cannot overlap', () async {
    final stream = StreamController<Uri>();
    final inbox = InviteLinkInbox([
      InviteLinkSource(links: stream.stream, initialLink: () async => null),
    ])..start();

    var inFlight = 0;
    var maxInFlight = 0;
    final joined = <String>[];
    inbox.bind((code) async {
      inFlight++;
      if (inFlight > maxInFlight) maxInFlight = inFlight;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      joined.add(code);
      inFlight--;
    });

    stream.add(Uri.parse('streamsync://join?code=AAA111'));
    stream.add(Uri.parse('streamsync://join?code=BBB222'));
    await Future<void>.delayed(const Duration(milliseconds: 40));

    expect(joined, ['AAA111', 'BBB222']);
    expect(maxInFlight, 1);

    await inbox.dispose();
    await stream.close();
  });

  test('ignores links that are not invites', () async {
    final stream = StreamController<Uri>();
    final inbox = InviteLinkInbox([
      InviteLinkSource(links: stream.stream, initialLink: () async => null),
    ])..start();

    final joined = <String>[];
    inbox.bind((code) async => joined.add(code));

    stream.add(Uri.parse('https://example.com/'));
    stream.add(Uri.parse('streamsync://join'));
    await pumpEventQueue();

    expect(joined, isEmpty);
    await inbox.dispose();
    await stream.close();
  });

  test('a failing join does not stop later invites', () async {
    final stream = StreamController<Uri>();
    final inbox = InviteLinkInbox([
      InviteLinkSource(links: stream.stream, initialLink: () async => null),
    ])..start();

    final joined = <String>[];
    inbox.bind((code) async {
      joined.add(code);
      if (code == 'AAA111') throw StateError('boom');
    });

    stream.add(Uri.parse('streamsync://join?code=AAA111'));
    stream.add(Uri.parse('streamsync://join?code=BBB222'));
    await pumpEventQueue();

    expect(joined, ['AAA111', 'BBB222']);
    await inbox.dispose();
    await stream.close();
  });
}
