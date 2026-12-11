#include "flutter_android_alerts.h"

#include <iostream>
#include <string>

int main() {
    using aether::krkr2_runtime::FlutterAndroidAlerts;
    constexpr auto first = "[TVP Console]  [ALERT_DIALOG] KiriKiri alert QA 1 | Slot ready | 存档 & status=good";
    constexpr auto second = "[TVP Console]  [ALERT_DIALOG] KiriKiri alert QA 2 | Second notice | complete";
    std::string argument;
    FlutterAndroidAlerts::Capture(first);
    {
        FlutterAndroidAlerts session;
        FlutterAndroidAlerts::Capture("[TVP Console]  Diagnostic mentioning [ALERT_DIALOG] inside the text.");
        FlutterAndroidAlerts::Capture("[ALERT_DIALOG] other logger | ignored");
        if (session.Take(argument)) return 1;
        FlutterAndroidAlerts::Capture(first);
        FlutterAndroidAlerts::Capture(second);
        if (!session.Take(argument) || argument != "KiriKiri alert QA 1 | Slot ready | 存档 & status=good") return 1;
        if (!session.Take(argument) || argument != "KiriKiri alert QA 2 | Second notice | complete") return 1;
        if (session.Take(argument)) return 1;
        FlutterAndroidAlerts::Capture(first);
        session.StopCapture();
        FlutterAndroidAlerts::Capture(second);
        {
            FlutterAndroidAlerts next;
            FlutterAndroidAlerts::Capture(second);
            if (!next.Take(argument) || argument != "KiriKiri alert QA 2 | Second notice | complete") return 1;
        }
        if (!session.Take(argument) || argument != "KiriKiri alert QA 1 | Slot ready | 存档 & status=good") return 1;
        if (session.Take(argument)) return 1;
    }
    FlutterAndroidAlerts reopened;
    if (reopened.Take(argument)) return 1;
    std::cout << "KiriKiri startup alerts stay ordered and expire with the owning session.\n";
}
