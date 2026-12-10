/// Screens reachable by voice or touch.
enum AppDestination {
  home('/', 'Home'),
  scan('/scan', 'Smart Scan'),
  items('/items', 'My Items'),
  doorsSigns('/doors-signs', 'Doors and Signs'),
  colour('/colour', 'Colour Finder'),
  settings('/settings', 'Settings'),
  profile('/profile', 'My Profile'),
  login('/login', 'Log in'),
  register('/register', 'Create account');

  const AppDestination(this.path, this.title);
  final String path;
  final String title;
}

/// Guidance / scanning controls.
enum ControlAction { start, pause, resume, stop, repeat, capture }

sealed class VoiceCommand {
  const VoiceCommand();
}

class NavigateCommand extends VoiceCommand {
  const NavigateCommand(this.destination);
  final AppDestination destination;

  @override
  bool operator ==(Object other) => other is NavigateCommand && other.destination == destination;
  @override
  int get hashCode => destination.hashCode;
  @override
  String toString() => 'Navigate(${destination.name})';
}

class BackCommand extends VoiceCommand {
  const BackCommand();
  @override
  bool operator ==(Object other) => other is BackCommand;
  @override
  int get hashCode => 1;
  @override
  String toString() => 'Back';
}

class ControlCommand extends VoiceCommand {
  const ControlCommand(this.action);
  final ControlAction action;

  @override
  bool operator ==(Object other) => other is ControlCommand && other.action == action;
  @override
  int get hashCode => action.hashCode;
  @override
  String toString() => 'Control(${action.name})';
}

class SignOutCommand extends VoiceCommand {
  const SignOutCommand();
  @override
  bool operator ==(Object other) => other is SignOutCommand;
  @override
  int get hashCode => 3;
  @override
  String toString() => 'SignOut';
}

/// "voice on" / "voice off": switches the app's spoken output.
class VoiceToggleCommand extends VoiceCommand {
  const VoiceToggleCommand({required this.on});
  final bool on;

  @override
  bool operator ==(Object other) => other is VoiceToggleCommand && other.on == on;
  @override
  int get hashCode => Object.hash(4, on);
  @override
  String toString() => 'Voice(${on ? 'on' : 'off'})';
}

enum ZoomAction { zoomIn, zoomOut, reset, max }

/// "zoom in", "zoom out", "reset zoom" or "zoom 2".
class ZoomCommand extends VoiceCommand {
  const ZoomCommand(ZoomAction this.action) : level = null;
  const ZoomCommand.to(double this.level) : action = null;
  final ZoomAction? action;
  final double? level;

  @override
  bool operator ==(Object other) => other is ZoomCommand && other.action == action && other.level == level;
  @override
  int get hashCode => Object.hash(5, action, level);
  @override
  String toString() => 'Zoom(${action?.name ?? level})';
}

enum SettingAction {
  slower, faster, biggerText, smallerText, darkMode, lightMode, offlineOn, offlineOff, language, palette,
}

/// Changes a setting by voice: "speak slower", "bigger text", "dark mode",
/// "change language to Sinhala", "use the glass theme".
class SettingCommand extends VoiceCommand {
  const SettingCommand(this.action, [this.value]);
  final SettingAction action;

  /// The language name or colour theme name, for those actions.
  final String? value;

  @override
  bool operator ==(Object other) => other is SettingCommand && other.action == action && other.value == value;
  @override
  int get hashCode => Object.hash(6, action, value);
  @override
  String toString() => 'Setting(${action.name}${value == null ? '' : ' $value'})';
}

class HelpCommand extends VoiceCommand {
  const HelpCommand();
  @override
  bool operator ==(Object other) => other is HelpCommand;
  @override
  int get hashCode => 2;
  @override
  String toString() => 'Help';
}

/// Result of interpreting one utterance.
class CommandMatch {
  const CommandMatch({required this.command, required this.normalisedText, required this.matchedPhrase});
  final VoiceCommand command;
  final String normalisedText;
  final String matchedPhrase;
}
