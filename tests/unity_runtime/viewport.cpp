#include "viewport.h"
#include <catch2/catch_test_macros.hpp>

using aether::unity::Viewport;

TEST_CASE("Unity fits a desktop canvas above the iPhone home indicator") {
    // 2556 x 1179, 3x, landscape insets 59 / 59 / 21 points.
    const auto game = Viewport{59, 0, 734, 372}.fit(16.0 / 9, 3);
    REQUIRE(std::round(game.width * 3) == 1984);
    REQUIRE(std::round(game.x * 3) == 286);
    REQUIRE(game.y == 0);
    REQUIRE(game.height == 372);

    // A virtual tap near the last row stays on the same game pixel.
    double x = game.x + game.width * 180 / 1600;
    double y = game.y + game.height * 850 / 900;
    REQUIRE(game.normalize(x, y));
    REQUIRE(std::round(x * 1600) == 180);
    REQUIRE(std::round(y * 900) == 850);
    x = 75;
    y = 350;
    REQUIRE_FALSE(game.normalize(x, y));
    x = 426;
    y = 380;
    REQUIRE_FALSE(game.normalize(x, y));
}

TEST_CASE("Unity centers a wide game on iPad and respects desktop aspect") {
    const Viewport tablet{0, 0, 1024, 768};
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
