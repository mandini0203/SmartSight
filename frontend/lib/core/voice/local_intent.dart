import '../api/models.dart';
import '../l10n/l10n.dart';

/// Understands the main task requests on the phone, for when the server
/// cannot be reached (or offline mode is on). A smaller copy of the
/// server's rule-based resolver: the server stays the main one.
class LocalIntentResolver {
  static final _rules = <(String, RegExp)>[
    ('read_signs', RegExp(r'\b(toilet|toilets|bathroom|washroom|restroom|loo|lavatory|wc|read|sign|signs|written)\b')),
    ('find_exit', RegExp(r'\b(exit|exits|way out|get out|door|doors|entrance|leave)\b')),
    ('find_seat', RegExp(r'\b(sit|seat|seats|chair|chairs|sofa|couch|bench|sitting)\b')),
    ('identify_colour', RegExp(r'\b(colour|color|colours|shade)\b')),
    ('describe_surroundings',
        RegExp(r'\b(describe|surroundings|around me|look around|what do you see|what can you see|in front of me|'
            r'what am i looking at|where am i|is the path clear|ahead)\b')),
  ];

  static final _find = RegExp(r'\b(find|locate|look for|search for|where is|where are|lost|where s)\b');

  /// Spoken names that differ from the detector's labels.
  static const _synonyms = {
    'phone': 'cell phone', 'mobile': 'cell phone', 'mobile phone': 'cell phone', 'smartphone': 'cell phone',
    'bag': 'handbag', 'purse': 'handbag', 'mug': 'cup', 'water bottle': 'bottle', 'computer': 'laptop',
    'remote control': 'remote', 'television': 'tv', 'sofa': 'couch', 'table': 'dining table', 'bike': 'bicycle',
    'fridge': 'refrigerator', 'plant': 'potted plant',
  };

  IntentResult resolve(String said) {
    final text = said.toLowerCase().replaceAll(RegExp(r"[^a-z0-9 ]+"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    final object = _object(text);
    final personal = RegExp(r'\bmy\b').hasMatch(text);
    // An object to find wins over the words around it ("find my bag").
    if (object != null && (_find.hasMatch(text) || text.split(' ').length <= 3) &&
        !RegExp(r'\b(colour|color|sit|seat|toilet|bathroom)\b').hasMatch(text)) {
      return _ok('find_object', 'Looking for ${personal ? 'your' : 'a'} ${object.$1}.', object: object, personal: personal);
    }
    for (final (intent, rule) in _rules) {
      if (rule.hasMatch(text)) {
        final toilet = intent == 'read_signs' && RegExp(r'\b(toilet|toilets|bathroom|washroom|restroom|loo|lavatory|wc)\b').hasMatch(text);
        return _ok(intent, switch (intent) {
          'read_signs' => toilet ? 'Looking for toilet signs.' : 'Reading signs, and looking for exits, toilets and doors.',
          'find_exit' => 'Looking for exit signs and doors.',
          'find_seat' => 'Looking for a place to sit.',
          'identify_colour' => 'Point the camera at the object to identify its colour.',
          _ => 'Describing your surroundings.',
        });
      }
    }
    if (_find.hasMatch(text)) {
      return const IntentResult(
        status: IntentStatus.needsClarification, intent: 'find_object', targetObject: null, targetLabel: null,
        personal: false, confidence: 0.3, message: 'What would you like me to find?',
        clarificationQuestion: 'What would you like me to find?',
      );
    }
    return const IntentResult(
      status: IntentStatus.unsupported, intent: null, targetObject: null, targetLabel: null, personal: false,
      confidence: 0, message: "Sorry, I didn't understand. You can say: find my phone, find the exit, "
          'find a place to sit, what colour is this, or describe my surroundings.',
    );
  }

  /// (spoken name, detector label) of the longest object name in the text.
  (String, String)? _object(String text) {
    (String, String)? best;
    void consider(String name, String label) {
      if ((best == null || name.length > best!.$1.length) && RegExp('\\b${RegExp.escape(name)}\\b').hasMatch(text)) {
        best = (name, label);
      }
    }

    for (final label in L10n.kObjectNames) {
      if (label != 'person') consider(label, label);
    }
    _synonyms.forEach(consider);
    return best;
  }

  IntentResult _ok(String intent, String message, {(String, String)? object, bool personal = false}) => IntentResult(
        status: IntentStatus.resolved, intent: intent, targetObject: object?.$1, targetLabel: object?.$2,
        personal: personal, confidence: 0.6, message: message,
      );
}
