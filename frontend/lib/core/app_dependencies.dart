import 'dart:typed_data';

import 'package:flutter/services.dart' show MissingPluginException, PlatformException;
import 'package:flutter/widgets.dart';

import 'actions/command_dispatcher.dart';
import 'api/api_client.dart';
import 'api/api_exception.dart';
import 'api/models.dart';
import 'auth/account_item_remote.dart';
import 'auth/auth_controller.dart';
import 'auth/google_auth.dart';
import 'auth/token_store.dart';
import 'backend_monitor.dart';
import 'camera/frame_source.dart';
import 'config/settings_controller.dart';
import 'feedback/earcons.dart';
import 'feedback/haptics.dart';
import 'feedback/speech_output.dart';
import 'guidance/guidance_controller.dart';
import 'offline/offline_scanner.dart';
import 'offline/on_device_models.dart';
import 'permissions/permission_service.dart';
import 'storage/item_repository.dart';
import 'voice/command_interpreter.dart';
import 'voice/speech_input.dart';

/// Everything the UI needs, created once and provided through [AppScope].
/// Tests construct this with fakes.
class AppDependencies {
  AppDependencies({
    required this.settings,
    required SmartSightApi Function(String baseUrl) apiFactory,
    required this.speechInput,
    required SpeechOutput speechOutput,
    required this.haptics,
    required this.frames,
    required this.permissions,
    required this.items,
    required TokenStore tokenStore,
    required GoogleAuth googleAuth,
    OnDeviceModels? onDevice,
    Earcons? earcons,
    DateTime Function()? clock,
  })  : _apiFactory = apiFactory,
        onDevice = onDevice ?? PlatformOnDeviceModels(),
        earcons = earcons ?? PlatformEarcons(),
        speechOutput = SwitchableSpeechOutput(speechOutput, enabled: () => settings.value.voiceEnabled),
        interpreter = CommandInterpreter() {
    offlineScanner = OfflineScanner(this.onDevice);
    _api = apiFactory(settings.value.backendUrl);
    _apiUrl = settings.value.backendUrl;
    backend = BackendMonitor(() => api);
    guidance = GuidanceController(
      frames: frames,
      speech: this.speechOutput,
      haptics: haptics,
      settings: () => settings.value,
      clock: clock,
    );
    settings.addListener(_onSettingsChanged);
    auth = AuthController(api: () => _api, store: tokenStore, google: googleAuth, clock: clock);
    auth.addListener(_onAuthChanged);
  }

  final SettingsController settings;
  final SmartSightApi Function(String baseUrl) _apiFactory;
  final SpeechInput speechInput;
  /// The app's voice; silent while voice is switched off.
  final SpeechOutput speechOutput;
  final Haptics haptics;
  final FrameSource frames;
  final PermissionService permissions;
  final ItemRepository items;
  final CommandInterpreter interpreter;

  /// The TFLite models inside the app, for offline mode.
  final OnDeviceModels onDevice;
  late final OfflineScanner offlineScanner;
  late final BackendMonitor backend;
  late final GuidanceController guidance;
  late final AuthController auth;

  /// Set by the app once the router exists.
  late CommandDispatcher dispatcher;

  /// Shared voice-bar state, so "Heard: ..." stays visible after the spoken
  /// command navigates to another screen.
  final ValueNotifier<bool> listening = ValueNotifier(false);
  final ValueNotifier<String?> lastHeard = ValueNotifier(null);

  /// Listening chimes.
  final Earcons earcons;

  /// Goes up each time the app asks a question and wants to hear the answer;
  /// the voice bar then starts listening by itself.
  final ValueNotifier<int> followUpListen = ValueNotifier(0);

  late SmartSightApi _api;
  late String _apiUrl;

  SmartSightApi get api => _api;

  bool get offlineMode => settings.value.offlineMode;

  /// Smart Scan: on the phone in offline mode, otherwise on the server.
  /// Doors and signs always need the server.
  Future<ScanResult> scan(
    Uint8List jpeg, {
    required String task,
    String? targetLabel,
    String? frameId,
    double? fovDegrees,
  }) async {
    if (!offlineMode || !OfflineScanner.tasks.contains(task)) {
      return api.scan(jpeg, task: task, targetLabel: targetLabel, frameId: frameId, fovDegrees: fovDegrees);
    }
    try {
      return await offlineScanner.scan(jpeg,
          task: task,
          targetLabel: targetLabel,
          frameId: frameId,
          fovDegrees: fovDegrees ?? settings.value.cameraFovDegrees);
    } on PlatformException catch (e) {
      debugPrint('On-device scan failed: ${e.message}');
      throw const ApiException(ApiErrorKind.server, 'The model on this phone could not analyse the photo.');
    } on MissingPluginException {
      throw const ApiException(ApiErrorKind.unsupported, 'Offline mode works only in the Android app.');
    }
  }

  void _onSettingsChanged() {
    final s = settings.value;
    if (s.backendUrl != _apiUrl) {
      _api.close();
      _apiUrl = s.backendUrl;
      _api = _apiFactory(s.backendUrl);
      backend.setApi(() => _api);
    }
    speechOutput.setRate(s.speechRate);
  }

  bool get voiceEnabled => settings.value.voiceEnabled;

  /// Switches the app's voice on or off (header button, Settings, or saying
  /// "voice on" / "voice off"). Each change is confirmed out loud while the
  /// voice can still be heard, and by vibration.
  Future<void> setVoiceEnabled(bool on) async {
    if (on == voiceEnabled) {
      await guidance.announce(on ? 'Voice is already on.' : 'Voice is already off.', remember: false);
      return;
    }
    await haptics.play(HapticCue.tap);
    if (on) {
      await settings.update(settings.value.copyWith(voiceEnabled: true));
      await guidance.announce('Voice on.', remember: false);
    } else {
      await speechOutput.speakAndWait('Voice off. Say voice on to hear me again.');
      await settings.update(settings.value.copyWith(voiceEnabled: false));
      await speechOutput.stop();
    }
  }

  /// Shows the signed-in user's items (synced with the server), or the guest
  /// list kept only on this phone.
  void _onAuthChanged() {
    final id = auth.user?.id;
    if (id != items.ownerId) items.switchAccount(id, remote: id == null ? null : AccountItemRemote(auth));
  }

  /// Production wiring.
  static AppDependencies device(SettingsController settings) {
    return AppDependencies(
      settings: settings,
      apiFactory: (url) => SmartSightApi(baseUrl: url),
      speechInput: DeviceSpeechInput(),
      speechOutput: DeviceSpeechOutput(
        modeProvider: () => settings.value.speechMode,
        screenReaderActive: () =>
            WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.accessibleNavigation,
      ),
      haptics: DeviceHaptics(enabled: () => settings.value.hapticsEnabled),
      frames: DeviceFrameSource(),
      permissions: DevicePermissionService(),
      items: FileItemRepository(),
      tokenStore: SecureTokenStore(),
      googleAuth: DeviceGoogleAuth(),
    );
  }
}

class AppScope extends InheritedWidget {
  const AppScope({super.key, required this.deps, required super.child});

  final AppDependencies deps;

  static AppDependencies of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppScope>();
    assert(scope != null, 'AppScope not found');
    return scope!.deps;
  }

  @override
  bool updateShouldNotify(AppScope oldWidget) => oldWidget.deps != deps;
}
