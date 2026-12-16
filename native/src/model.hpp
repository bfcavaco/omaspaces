// Boards (which tiles per monitor, §8.1), layout (§8.2, QML parity), the per-frame plan with
// geometry (§7.3) and culling (§7.2). Rebuilt from Hyprland's state every frame: nothing cached
// can go stale (only weak references are kept between frames).
#pragma once

#include "common.hpp"

OMASPACES_NS {
    struct SSelection {
        MONITORID monitor   = MONITOR_INVALID;
        WsNum     workspace = 0;
        int       lastIndex = 0;    // index in its board when last seen: the fallback if the id goes away
        bool      shown     = true; // false after the pointer moved to empty space
        bool      operator==(const SSelection&) const = default;
    };

    struct SBoardTile {
        WsNum           id = 0;
        PHLWORKSPACEREF ws; // empty for a placeholder (a block workspace that does not exist yet)
    };

    struct SBoard {
        int                               n        = 0;
        int                               active   = -1; // index of the monitor's active workspace, -1 if it is not a tile
        int                               blockEnd = 0;  // the first guest's index (n without guests): [0, blockEnd) is the block
        std::array<SBoardTile, kMaxTiles> tiles;
    };

    struct SLayout {
        int    n = 0, cols = 1, rows = 1;
        double tileW = 0, tileH = 0, gap = 0, x0 = 0, y0 = 0;
    };

    // One tile as drawn in this frame. Boxes are monitor-local and logical.
    struct STilePlan {
        CBox            box;
        PHLWORKSPACEREF ws;
        WsNum           id    = 0;
        int             index = 0;
        float           radius = 0, shadowA = 0, frameA = 0, grey = 0, wallA = 0.9F;
        float           liveWallDim = 0; // bg rect over the live wallpaper: the 0.9 wallpaper alpha of small tiles
        float           z = 1;           // the tile's zoom as drawn (1.09 selected, OutBack in between)
        float           blurW = 0;       // big tile: the weight of its layers' live blur, e or 1 (render.cpp); small tiles: none
        float           e = 0;           // big tile: its zoom (0 in its slot, 1 full screen)
        bool            big = false, active = false, selected = false, liveWallpaper = false; // big: the origin or target while OPENING or CLOSING
    };

    struct SFramePlan {
        bool                   empty = true, scrimCovered = false;
        int                    culled = 0, tiles = 0;
        float                  e = 1, R = 0;
        SLayout                layout;
        std::vector<STilePlan> order; // plain tiles by index, then the zoomed selection, then the big tile (QML's z)
        std::optional<CBox>    insertBar; // a tile dragged from another monitor: where it would go in (reorder.cpp)
    };

    inline constexpr double kShadowPad    = 48; // blur radius of the tile shadow (Service.qml)
    inline constexpr double kShadowOffset = 9;  // shadow moved down
    inline constexpr double kFrameWidth   = 3;  // active-workspace frame, outside the picture

    // QML Style.space(px): max(1, round(px * k)).
    int     space(double px, double k);
    SLayout layoutFor(int n, double W, double H, double k);
    CBox    tileBox(const SLayout& L, int index);
    void    buildBoard(const PHLMONITOR& mon, SBoard& out);

    struct SMonFrame;
    // Fills f.board and f.plan for the frame presented at t.
    void planFrame(const PHLMONITOR& mon, SMonFrame& f, Time::steady_tp t);

    // The tile under a global position, from each monitor's last plan (topmost first): the pointer.
    std::optional<SSelection> tileAt(const Vector2D& global);

    // Is ws on any monitor's current board? (the re-assert)
    bool onAnyBoard(const PHLWORKSPACE& ws);
}
