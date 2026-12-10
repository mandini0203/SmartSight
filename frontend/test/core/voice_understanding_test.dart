import 'package:flutter_test/flutter_test.dart';
import 'package:smartsight/core/api/models.dart';
import 'package:smartsight/core/voice/command_interpreter.dart';
import 'package:smartsight/core/voice/local_intent.dart';
import 'package:smartsight/core/voice/voice_command.dart';

void main() {
  final i = CommandInterpreter();
  VoiceCommand? cmd(String s) => i.interpret(s)?.command;

  test('screens named inside a longer sentence', () {
    expect(cmd('I want to go to settings'), const NavigateCommand(AppDestination.settings));
    expect(cmd('can you take me to my items please'), const NavigateCommand(AppDestination.items));
    expect(cmd('open the colour finder for me'), const NavigateCommand(AppDestination.colour));
    expect(cmd('I need the doors and signs'), const NavigateCommand(AppDestination.doorsSigns));
  });

  test('misheard short commands are still understood', () {
    expect(cmd('smart scam'), const NavigateCommand(AppDestination.scan));
    expect(cmd('colour fender'), const NavigateCommand(AppDestination.colour));
    expect(cmd('settins'), const NavigateCommand(AppDestination.settings));
    expect(cmd('paws'), isNull, reason: 'too short to guess');
  });

  test('settings by voice', () {
    expect(cmd('speak slower'), const SettingCommand(SettingAction.slower));
    expect(cmd('you are too fast'), const SettingCommand(SettingAction.slower));
    expect(cmd('make the text bigger'), const SettingCommand(SettingAction.biggerText));
    expect(cmd('night mode'), const SettingCommand(SettingAction.darkMode));
    expect(cmd('go offline'), const SettingCommand(SettingAction.offlineOn));
    expect(cmd('change the language to Tamil'), const SettingCommand(SettingAction.language, 'tamil'));
    expect(cmd('Sinhalese'), const SettingCommand(SettingAction.language, 'sinhala'));
    expect(cmd('use the glass theme'), const SettingCommand(SettingAction.palette, 'glass'));
    expect(cmd('switch to yellow on black'), const SettingCommand(SettingAction.palette, 'yellow on black'));
  });

  test('real-world requests are left for the task resolver', () {
    for (final s in ['where is the toilet', 'find my phone', 'the bus stop', 'is anyone sitting here',
                     'what am I looking at', 'read that sign', 'I want to sit down']) {
      expect(cmd(s), isNull, reason: s);
    }
  });

  group('the phone understands tasks without the server', () {
    final local = LocalIntentResolver();
    for (final (said, intent, label) in [
      ('find my phone', 'find_object', 'cell phone'),
      ('where is my bag', 'find_object', 'handbag'),
      ('where is the toilet', 'read_signs', null),
      ('read that sign', 'read_signs', null),
      ('find the exit', 'find_exit', null),
      ('I want to sit down', 'find_seat', null),
      ('is anyone sitting here', 'find_seat', null),
      ('what colour is this', 'identify_colour', null),
      ('what am I looking at', 'describe_surroundings', null),
    ]) {
      test(said, () {
        final r = local.resolve(said);
        expect(r.status, IntentStatus.resolved);
        expect(r.intent, intent);
        expect(r.targetLabel, label);
      });
    }
    test('"find" alone asks what to find', () {
      expect(local.resolve('find').status, IntentStatus.needsClarification);
    });
  });
}
