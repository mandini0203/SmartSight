import 'voice_command.dart';

/// Deterministic interpreter for in-app voice commands.
///
/// 1. Normalise the recognised text (lower case, strip punctuation, drop the
///    wake word and politeness words, unify spelling variants).
/// 2. Strip one leading navigation verb ("go to", "open", ...).
/// 3. Look the remainder up in a fixed alias table. The whole utterance must
///    match, so "the bus stop" never triggers Stop.
///
/// Anything that does not match is not an app command. The caller can send it
/// to the backend task-intent resolver (for example "find my phone").
class CommandInterpreter {
  CommandInterpreter() {
    for (final entry in _aliases.entries) {
      for (final phrase in entry.value) {
        final key = normalise(phrase);
        assert(!_lookup.containsKey(key), 'Duplicate alias "$key"');
        _lookup[key] = entry.key;
      }
    }
  }

  final Map<String, VoiceCommand> _lookup = {};

  static const _navVerbs = [
    'take me to the', 'take me to', 'navigate to', 'switch to', 'go to the', 'go to', 'open the', 'open',
    'show me the', 'show me', 'show the', 'show', 'launch', 'start the', 'bring up',
  ];

  static const _numbers = ['one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'ten'];

  /// "zoom 2", "zoom to 2.5x", "zoom in three times" (the point of 2.5 is
  /// already a space here).
  static final _zoomLevel = RegExp(r'^(?:set )?zoom (?:in )?(?:to |level )?(\d{1,2}|'
      '${_numbers.join('|')}'
      r')(?: (?:point )?(\d))? ?(?:x|times|time)?$');

  static const _fillers = [
    'hey smartsight', 'ok smartsight', 'okay smartsight', 'smartsight', 'please', 'could you', 'can you',
    'would you', 'thanks', 'thank you',
  ];

  static final Map<VoiceCommand, List<String>> _aliases = {
    const NavigateCommand(AppDestination.home): [
      'home', 'home screen', 'dashboard', 'main menu', 'menu', 'main screen', 'return to the dashboard',
      'return to dashboard', 'go home', 'back to home', 'back to the dashboard', 'back to dashboard',
    ],
    const NavigateCommand(AppDestination.scan): [
      'smart scan', 'scan screen', 'smart environment scan', 'environment scan', 'scanner', 'smart scanner',
    ],
    const NavigateCommand(AppDestination.items): [
      'my items', 'items', 'personal items', 'my personal items', 'my things', 'my belongings', 'belongings',
    ],
    const NavigateCommand(AppDestination.doorsSigns): [
      'doors and signs', 'doors', 'signs', 'doors and signs assistant', 'door and sign', 'doors signs',
      'signs and doors', 'exit finder',
    ],
    const NavigateCommand(AppDestination.colour): [
      'colour finder', 'colour', 'colours', 'colour identifier', 'colour detector', 'colour screen',
    ],
    const NavigateCommand(AppDestination.settings): ['settings', 'preferences', 'options', 'setup'],
    const NavigateCommand(AppDestination.profile): [
      'my profile', 'profile', 'my account', 'account', 'my details', 'account details',
    ],
    const NavigateCommand(AppDestination.login): ['log in', 'login', 'sign in', 'signin', 'log me in'],
    const NavigateCommand(AppDestination.register): [
      'register', 'sign up', 'signup', 'create account', 'create an account', 'new account', 'registration',
    ],
    const SignOutCommand(): ['sign out', 'log out', 'logout', 'sign me out', 'log me out'],
    const BackCommand(): ['back', 'go back', 'previous screen', 'previous'],
    const ControlCommand(ControlAction.start): [
      'start', 'start scanning', 'start scan', 'begin', 'begin scanning', 'start guidance', 'go',
      'continuous scan', 'keep scanning',
    ],
    const ControlCommand(ControlAction.pause): [
      'pause', 'pause scanning', 'pause guidance', 'hold on', 'wait', 'hold',
    ],
    const ControlCommand(ControlAction.resume): [
      'resume', 'resume scanning', 'resume guidance', 'continue', 'continue scanning', 'carry on', 'unpause',
    ],
    const ControlCommand(ControlAction.stop): [
      'stop', 'stop scanning', 'stop guidance', 'cancel', 'end', 'finish', 'quiet', 'be quiet', 'shut up',
    ],
    const ControlCommand(ControlAction.repeat): [
      'repeat', 'say again', 'say that again', 'repeat that', 'what did you say', 'pardon', 'again',
      'repeat guidance', 'repeat last',
    ],
    const ControlCommand(ControlAction.capture): [
      'capture', 'take a picture', 'take picture', 'take a photo', 'take photo', 'analyse', 'analyse now',
      'check', 'look', 'snap', 'scan', 'scan now', 'capture frame', 'what is this',
    ],
    const VoiceToggleCommand(on: true): [
      'voice on', 'turn voice on', 'turn on voice', 'turn the voice on', 'turn on the voice', 'switch voice on',
      'switch on voice', 'enable voice', 'unmute', 'sound on', 'speak to me', 'talk to me',
    ],
    const VoiceToggleCommand(on: false): [
      'voice off', 'turn voice off', 'turn off voice', 'turn the voice off', 'turn off the voice',
      'switch voice off', 'switch off voice', 'disable voice', 'mute', 'sound off', 'stop talking', 'silent mode',
    ],
    const ZoomCommand(ZoomAction.zoomIn): [
      'zoom in', 'zoom', 'closer', 'zoom closer', 'zoom more', 'bigger', 'magnify', 'increase zoom',
    ],
    const ZoomCommand(ZoomAction.zoomOut): [
      'zoom out', 'wider', 'zoom less', 'smaller', 'decrease zoom', 'zoom back',
    ],
    const ZoomCommand(ZoomAction.reset): [
      'reset zoom', 'no zoom', 'normal zoom', 'zoom off', 'zoom reset', 'clear zoom',
    ],
    const ZoomCommand(ZoomAction.max): ['maximum zoom', 'max zoom', 'full zoom', 'zoom all the way', 'zoom in fully'],
    const HelpCommand(): [
      'help', 'commands', 'what can i say', 'list commands', 'voice commands', 'what can you do', 'how do i use this',
    ],
    const SettingCommand(SettingAction.slower): [
      'speak slower', 'talk slower', 'slower', 'slow down', 'speak more slowly', 'too fast', 'you are too fast',
    ],
    const SettingCommand(SettingAction.faster): [
      'speak faster', 'talk faster', 'faster', 'speed up', 'speak more quickly', 'too slow', 'you are too slow',
    ],
    const SettingCommand(SettingAction.biggerText): [
      'bigger text', 'larger text', 'make text bigger', 'make the text bigger', 'increase text size', 'big text',
      'i can not read this', 'text too small',
    ],
    const SettingCommand(SettingAction.smallerText): [
      'smaller text', 'make text smaller', 'make the text smaller', 'decrease text size', 'text too big',
    ],
    const SettingCommand(SettingAction.darkMode): [
      'dark mode', 'dark theme', 'turn on dark mode', 'night mode', 'switch to dark mode', 'too bright',
    ],
    const SettingCommand(SettingAction.lightMode): [
      'light mode', 'light theme', 'turn on light mode', 'day mode', 'switch to light mode', 'too dark',
    ],
    const SettingCommand(SettingAction.offlineOn): [
      'offline mode', 'turn on offline mode', 'offline mode on', 'go offline', 'work offline', 'use offline mode',
    ],
    const SettingCommand(SettingAction.offlineOff): [
      'online mode', 'turn off offline mode', 'offline mode off', 'go online', 'use the server',
    ],
  };

  /// "change the language to Sinhala", "speak Tamil", "Japanese please".
  static final _language = RegExp(r'^(?:(?:change|switch|set)(?: the)?(?: app)?(?: language)?(?: to)?|language|'
      r'speak(?: in)?|use|in) (english|sinhala|sinhalese|tamil|japanese)(?: language)?$|'
      r'^(english|sinhala|sinhalese|tamil|japanese)(?: language)?$');

  /// "use the glass theme", "glass colours", "switch to yellow on black".
  static final _palette = RegExp(r'^(?:(?:use|switch to|change to|set|apply|turn on)(?: the)? )?'
      r'(glass|normal|midnight|blue and orange|teal and pink|black and white|yellow on black)'
      r'(?: theme| colours| colour theme| mode| look)?$');

  /// Words that show a sentence is asking to open a screen.
  static final _wantsScreen =
      RegExp(r'\b(go|open|take me|show|switch|bring|want|need|launch|navigate|get me|move)\b');

  /// Screen names distinct enough to find inside a longer sentence.
  static final List<(String, NavigateCommand)> _screenNames = [
    for (final e in _aliases.entries)
      if (e.key is NavigateCommand)
        for (final p in e.value)
          if (p.contains(' ') || const {'settings', 'preferences', 'dashboard', 'home', 'register'}.contains(p))
            (normalise(p), e.key as NavigateCommand),
  ]..sort((a, b) => b.$1.length.compareTo(a.$1.length));

  /// All phrases, for help screens and tests.
  static Map<VoiceCommand, List<String>> get aliases => _aliases;

  static String normalise(String text) {
    var t = text.toLowerCase().replaceAll('’', "'");
    t = t.replaceAll(RegExp(r'\bcolor\b'), 'colour').replaceAll(RegExp(r'\bcolors\b'), 'colours');
    t = t.replaceAll(RegExp(r'\banalyze\b'), 'analyse');
    t = t.replaceAll('&', ' and ');
    t = t.replaceAll(RegExp(r"[^a-z0-9' ]+"), ' ').replaceAll("'", '');
    for (final f in _fillers) {
      t = t.replaceAll(RegExp('\\b${RegExp.escape(f)}\\b'), ' ');
    }
    return t.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  CommandMatch? interpret(String recognised) {
    final text = normalise(recognised);
    if (text.isEmpty) return null;

    final direct = _lookup[text];
    if (direct != null) return CommandMatch(command: direct, normalisedText: text, matchedPhrase: text);

    final zoom = _zoomLevel.firstMatch(text);
    if (zoom != null) {
      final whole = int.tryParse(zoom[1]!) ?? _numbers.indexOf(zoom[1]!) + 1;
      final fraction = zoom[2] == null ? 0 : int.parse(zoom[2]!) / 10;
      return CommandMatch(command: ZoomCommand.to(whole + fraction.toDouble()), normalisedText: text, matchedPhrase: text);
    }

    for (final verb in _navVerbs) {
      if (text.startsWith('$verb ')) {
        final rest = text.substring(verb.length + 1);
        final cmd = rest == 'scan' ? const NavigateCommand(AppDestination.scan) : _lookup[rest];
        // Only screens can follow a navigation verb ("open stop" is not a command).
        if (cmd is NavigateCommand) {
          return CommandMatch(command: cmd, normalisedText: text, matchedPhrase: rest);
        }
      }
    }

    final language = _language.firstMatch(text);
    if (language != null) {
      final name = (language[1] ?? language[2])!;
      return CommandMatch(
        command: SettingCommand(SettingAction.language, name == 'sinhalese' ? 'sinhala' : name),
        normalisedText: text,
        matchedPhrase: name,
      );
    }
    final palette = _palette.firstMatch(text);
    if (palette != null && (palette[1] == 'glass' || text != palette[1])) {
      // A bare "normal" or "midnight" is too vague; a bare "glass" is not.
      return CommandMatch(
          command: SettingCommand(SettingAction.palette, palette[1]), normalisedText: text, matchedPhrase: palette[1]!);
    }

    // "I want to go to settings", "can you take me to my items".
    if (_wantsScreen.hasMatch(text)) {
      for (final (name, cmd) in _screenNames) {
        if (RegExp('\\b${RegExp.escape(name)}\\b').hasMatch(text)) {
          return CommandMatch(command: cmd, normalisedText: text, matchedPhrase: name);
        }
      }
    }
    return _closest(text);
  }

  /// Short commands the speech recogniser got slightly wrong: "smart scam",
  /// "colour fender", "settins". Long sentences are left to the task resolver.
  CommandMatch? _closest(String text) {
    if (text.length < 5 || text.split(' ').length > 4) return null;
    String? best;
    var bestScore = 0.0;
    for (final phrase in _lookup.keys) {
      if (phrase.length < 5) continue;
      final score = similarity(text, phrase);
      if (score > bestScore) {
        bestScore = score;
        best = phrase;
      }
    }
    if (best == null || bestScore < 0.8) return null;
    return CommandMatch(command: _lookup[best]!, normalisedText: text, matchedPhrase: best);
  }

  /// 1 for identical strings, 0 for nothing in common (edit distance).
  static double similarity(String a, String b) {
    if (a == b) return 1;
    var prev = List<int>.generate(b.length + 1, (j) => j);
    for (var i = 1; i <= a.length; i++) {
      final cur = List<int>.filled(b.length + 1, 0)..[0] = i;
      for (var j = 1; j <= b.length; j++) {
        final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
        cur[j] = [prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost].reduce((x, y) => x < y ? x : y);
      }
      prev = cur;
    }
    return 1 - prev[b.length] / (a.length > b.length ? a.length : b.length);
  }
}
