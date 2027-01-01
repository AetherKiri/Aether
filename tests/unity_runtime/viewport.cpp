#include "viewport.h"
#include <catch2/catch_test_macros.hpp>

using aether::unity::Viewport;

TEST_CASE("Unity uses the full landscape height between iPhone cutouts") {
    // 2556 x 1179, 3x, landscape insets 59 / 59 / 21 points.
    const Viewport phone{0, 0, 852, 393}, safe{59, 0, 734, 372};
    const auto game = phone.fitGame(safe, 16.0 / 9, 3, true);
    REQUIRE(std::round(game.width * 3) == 2096);
    REQUIRE(std::round(game.x * 3) == 230);
    REQUIRE(game.y == 0);
    REQUIRE(game.height == 393);
    const auto wide = phone.fitGame(safe, 21.0 / 9, 3, true);
    REQUIRE(wide.x == 59);
    REQUIRE(wide.width == 734);

    // A virtual tap near the last row stays on the same game pixel.
    double x = game.x + game.width * 180 / 1600;
    double y = game.y + game.height * 850 / 900;
    REQUIRE(game.normalize(x, y));
    REQUIRE(std::round(x * 1600) == 180);
    REQUIRE(std::round(y * 900) == 850);
    x = 75;
    y = 350;
    REQUIRE_FALSE(game.normalize(x, y));
    x = 2325.0 / 3;
    y = 1178.0 / 3;
    REQUIRE(game.normalize(x, y));
    REQUIRE(std::round(x * 2096) == 2095);
    REQUIRE(std::round(y * 1179) == 1178);
    x = 426;
    y = 393;
    REQUIRE_FALSE(game.normalize(x, y));
}

TEST_CASE("Unity centers a wide game on iPad and respects desktop aspect") {
    const Viewport tablet{0, 0, 1024, 768};
    const auto inset = tablet.fitGame({0, 0, 1024, 748}, 4.0 / 3, 2, false);
    REQUIRE(inset.height == 748);
    const auto wide = tablet.fit(16.0 / 9, 2);
    REQUIRE(wide.x == 0);
    REQUIRE(wide.y == 96);
    REQUIRE(wide.width == 1024);
    REQUIRE(wide.height == 576);
    const auto classic = tablet.fit(4.0 / 3, 2);
    REQUIRE(classic.width == 1024);
    REQUIRE(classic.height == 768);
    double x = 512, y = 30;
    REQUIRE_FALSE(wide.normalize(x, y));
}

TEST_CASE("Unity limits landscape phone drawable pixels independently of the input area") {
    const Viewport phone{0, 0, 852, 393};
    const auto fit = phone.fitGame({59, 0, 734, 372}, 16.0 / 9, 3, true);
    const double scale = fit.drawableScale(3, true);
    REQUIRE(std::round(fit.width * scale) == 1600);
    REQUIRE(std::round(fit.height * scale) == 900);
    REQUIRE(static_cast<int>(fit.height * static_cast<float>(scale)) == 900);
    double x = 426, y = 392;
    REQUIRE(fit.normalize(x, y));
    REQUIRE(std::round(x * fit.width * scale) == 800);
    REQUIRE(std::round(y * fit.height * scale) == 898);

    const auto classic = phone.fit(4.0 / 3, 3);
    REQUIRE(std::round(classic.width * classic.drawableScale(3, true)) == 1200);
    REQUIRE(fit.drawableScale(2, true) == 2);
    REQUIRE(fit.drawableScale(3, false) == 3);
    const Viewport portrait{0, 0, 393, 852}, empty{};
    REQUIRE(portrait.drawableScale(3, true) == 3);
    REQUIRE(empty.drawableScale(3, true) == 3);
}

TEST_CASE("Full HD uses more drawable pixels without moving the phone input region") {
    const Viewport phone{0, 0, 852, 393};
    const auto fit = phone.fitGame({59, 0, 734, 372}, 16.0 / 9, 3, true);
    const auto scale = fit.drawableScale(3, true, true);
    REQUIRE(std::round(fit.width * scale) == 1920);
    REQUIRE(static_cast<int>(fit.height * static_cast<float>(scale)) == 1080);
    REQUIRE(fit.drawableScale(2, true, true) == 2);
    REQUIRE(fit.drawableScale(3, false, true) == 3);
    double x = 426, y = 392;
    REQUIRE(fit.normalize(x, y));
    REQUIRE(std::round(x * fit.width * scale) == 960);
    REQUIRE(std::round(y * fit.height * scale) == 1077);
}
