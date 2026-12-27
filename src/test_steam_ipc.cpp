#include "steam_presence.hpp"

#include <iostream>
#include <string>

int main() {
    using namespace mhwilds_presence;

    {
        const std::string cn = "怪物猎人：荒野 - 狩猎历战锁刃龙中（4/4）· 太刀 [天堑沙原大本营测试超长截断]";
        const std::string cut = TruncateUtf8Bytes(cn, kSteamExtraInfoMaxBytes);
        std::cout << "[UnitTest] TruncateUtf8Bytes len=" << cut.size()
                  << " (<= 63): " << cut << "\n";
        if (cut.size() > kSteamExtraInfoMaxBytes || cut.empty()) {
            std::cerr << "[FAIL] UTF-8 truncation check failed\n";
            return 2;
        }
    }

    SteamPresenceClient client(kMHWildsAppId);
    client.SetLogger([](const std::string& msg) {
        std::cout << "[SteamIPC] " << msg << "\n";
    });

    if (!client.Initialize()) {
        std::cerr << "[FAIL] SteamPresenceClient::Initialize failed: "
                  << client.LastError() << "\n";
        return 1;
    }

    const uint64_t displayed_app = client.GetLocalDisplayedAppId();
    const uint64_t lobby_id = client.GetLocalLobbySteamId();
    const std::string displayed_title = client.GetLocalDisplayedTitle();

    std::cout << "[OK] Connected! SteamID64=" << client.SteamId()
              << " AccountID=" << client.AccountId()
              << " TargetAppID=" << client.AppId()
              << " CurrentDisplayedAppID=" << displayed_app
              << " LobbySteamID=" << lobby_id
              << " CurrentDisplayedTitle='" << displayed_title << "'\n";

    client.Shutdown();
    std::cout << "[OK] Clean shutdown complete.\n";
    return 0;
}
