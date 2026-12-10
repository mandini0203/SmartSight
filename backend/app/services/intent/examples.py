"""Example sentences for each task, used by the pretrained sentence model.

The model is not retrained: a request is matched to the task whose examples
mean the most similar thing. Examples are written in English, Sinhala, Tamil
and Japanese. The evaluation sentences in ``tests/data/intent_eval.json`` are
deliberately different from these, so the accuracy figure is not inflated.
"""

from __future__ import annotations

from app.schemas.intent import Intent

EXAMPLES: dict[Intent, list[str]] = {
    Intent.FIND_OBJECT: [
        "help me find my things", "where did I put it", "I can't find it anywhere", "I dropped something",
        "look for my stuff", "something fell on the floor", "I misplaced something", "locate an object for me",
        "මගේ දේ හොයන්න", "මට එක හොයාගන්න බෑ", "මම යමක් බිම දැම්මා",
        "என் பொருளைத் தேடு", "நான் எதையோ தொலைத்துவிட்டேன்", "எதையோ கீழே போட்டுவிட்டேன்",
        "私の物をさがして", "何かを落としました", "どこに置いたかわからない",
        "මගේ බෑග් එක කොහෙද", "මගේ ෆෝන් එක හොයලා දෙන්න", "என் கைபேசி எங்கே", "என் பையைக் காணவில்லை", "携帯がみつからない", "かばんはどこ",
    ],
    Intent.FIND_EXIT: [
        "how do I get out", "I need to leave this place", "show me the way out", "where is the exit",
        "I want to go outside", "where is the door", "get me out of this room", "which way to leave the building",
        "emergency exit", "where is the entrance",
        "පිටවීම කොහෙද", "මට එළියට යන්න ඕනේ", "දොර කොහෙද",
        "வெளியே செல்லும் வழி எங்கே", "நான் வெளியே போக வேண்டும்", "கதவு எங்கே",
        "出口はどこ", "外に出たい", "ドアはどこですか",
        "මට මේ ගොඩනැගිල්ලෙන් පිටවෙන්න ඕනේ", "මම කොහොමද එළියට යන්නේ", "இந்தக் கட்டிடத்திலிருந்து எப்படி வெளியேறுவது", "வெளியேறும் வழியைக் காட்டு", "どうやって外に出ますか", "非常口はどこ",
    ],
    Intent.FIND_SEAT: [
        "I want to sit down", "is there an empty seat", "find me a chair", "my legs are tired, somewhere to rest",
        "is this seat taken", "can I sit here", "I need to rest for a while", "find a free place to sit",
        "is anyone sitting here", "a bench to sit on",
        "මට වාඩි වෙන්න ඕනේ", "හිස් පුටුවක් තියෙනවද", "මෙතන කවුරු හරි ඉන්නවද",
        "எனக்கு உட்கார வேண்டும்", "காலியான இருக்கை இருக்கிறதா", "இங்கே யாராவது உட்கார்ந்திருக்கிறார்களா",
        "座りたい", "空いている席はありますか", "ここに誰か座っていますか",
        "මට මහන්සියි, ඉඳගන්න තැනක් තියෙනවද", "මට විවේක ගන්න ඕනේ", "எனக்கு களைப்பாக இருக்கிறது, உட்கார இடம் உண்டா", "நான் ஓய்வெடுக்க வேண்டும்", "疲れたので座る場所はありますか", "休みたい",
    ],
    Intent.IDENTIFY_COLOUR: [
        "what colour is this", "tell me the colour", "is this shirt blue or black", "does this match",
        "which colour are these socks", "is it red", "what shade is it", "help me pick matching clothes",
        "මේකේ පාට මොකක්ද", "මේ කමිසය නිල්ද කළුද",
        "இது என்ன நிறம்", "இந்தச் சட்டை நீலமா கருப்பா",
        "これは何色", "このシャツは青ですか黒ですか",
        "මේ ඇඳුම මොන පාටද", "මේ මේස් ගැලපෙනවද", "இந்த ஆடை என்ன நிறம்", "இந்தக் காலுறைகள் பொருந்துகின்றனவா", "この服は何色ですか", "この靴下は合っていますか",
    ],
    Intent.DESCRIBE_SURROUNDINGS: [
        "what is around me", "describe the room", "what do you see", "what is in front of me",
        "is the path clear", "is there anything in my way", "where am I", "tell me about this place",
        "what am I looking at", "are there people here", "is it safe to walk forward",
        "මගේ වටේ මොනවද තියෙන්නේ", "ඉස්සරහ මොනවද තියෙන්නේ", "පාර පැහැදිලිද",
        "என்னைச் சுற்றி என்ன இருக்கிறது", "எனக்கு முன்னால் என்ன இருக்கிறது", "வழி தெளிவாக இருக்கிறதா",
        "周りに何がありますか", "目の前に何がありますか", "道は空いていますか",
        "මම කොහෙද ඉන්නේ", "මගේ පාරේ බාධා තියෙනවද", "நான் எங்கே இருக்கிறேன்", "என் வழியில் தடை இருக்கிறதா", "ここはどこですか", "前に障害物はありますか",
    ],
    Intent.READ_SIGNS: [
        "where is the toilet", "I need the bathroom", "I need to pee", "where can I wash my hands",
        "read the sign", "what does it say", "what is written here", "read this notice for me",
        "which one is the ladies room", "is this the men's room", "read the board",
        "වැසිකිළිය කොහෙද", "මේ පුවරුවේ මොකක්ද ලියලා තියෙන්නේ",
        "கழிப்பறை எங்கே", "இந்தப் பலகையில் என்ன எழுதியிருக்கிறது",
        "トイレはどこ", "看板に何て書いてある",
        "මට වැසිකිළියට යන්න ඕනේ", "නාන කාමරය කොහෙද", "මේකේ ලියලා තියෙන්නේ මොකක්ද", "எனக்குக் கழிப்பறைக்குப் போக வேண்டும்", "குளியலறை எங்கே", "இதில் என்ன எழுதியிருக்கிறது", "トイレに行きたいです", "お手洗いはどこですか", "これは何と書いてありますか",
    ],
}

# Things that are not real-world tasks: small talk, app control, unrelated.
NOT_A_TASK: list[str] = [
    "hello", "how are you", "thank you very much", "what time is it", "what is the weather today",
    "tell me a joke", "who are you", "good morning", "play some music", "call my mother",
    "set an alarm", "I love you", "what is your name", "never mind", "ok", "yes", "no",
    "open the settings", "go back to the home screen", "turn the volume up",
    "ආයුබෝවන්", "ස්තූතියි", "வணக்கம்", "நன்றி", "こんにちは", "ありがとう",
]
