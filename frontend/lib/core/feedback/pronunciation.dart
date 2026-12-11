/// Last changes to text before it is spoken, so the voice says it the way a
/// person would.
///
/// * "NIC" (National Identity Card) is said as letters, "N I C", not as the
///   word "nick".
/// * An NIC number (9 digits and V or X, or 12 digits) is read one character
///   at a time, "9 8 0 9 3 2 3 8 9 V", not as one large number.
library;

final _nicWord = RegExp(r'\bNIC(s?)\b');
final _nicNumber = RegExp(r'\b(\d{9}[VvXx]|\d{12})\b');

String forSpeech(String text) => text
    .replaceAllMapped(_nicNumber, (m) => m[1]!.toUpperCase().split('').join(' '))
    .replaceAllMapped(_nicWord, (m) => m[1]!.isEmpty ? 'N I C' : 'N I Cs');
