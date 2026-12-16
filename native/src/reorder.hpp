// Reorder (M3a, design §9.6): drag a tile to another place on its monitor's board, or move the
// selected tile one place with Shift+arrows, as Service.qml does (orderFrom/orderTo, slotFor,
// beginDrag, dragOver, endDrag, settle, shift), and commit by renumbering workspaces.
//
// Gesture (QML parity, Service.qml:908-954, 1166-1178, 1532-1566, 2062-2125):
//   - a left press on a tile that moves more than space(8) (Manhattan, input.cpp clickSlop) while
//     OPEN picks the tile up: it becomes the selection, scales to 0.92 (130 ms OutBack 1.4) and is
//     drawn above everything at its grid place plus the pointer's travel since the press;
//   - the tile under the pointer, by the grid places (not the boxes drawn now), is the target; the
//     tiles between the two places (placeholders too) glide one place over, 200 ms Bezier
//     0.23,1,0.32,1 (QML Style.easeOut); over a gap, a non-target or off the board the last target
//     stays; hover selection is suspended while a move is under way;
//   - release: the tile glides into its place, back to its zoom, and the move commits;
//   - Escape cancels the drag only (the tiles glide back, the overview stays OPEN), Alt+Up closes
//     without a commit, every other key is swallowed;
//   - Shift+arrows move the selected tile one place (a row for Up/Down), with the same glide; a
//     held Shift+arrow repeats, each repeat ignored while the previous move settles (QML shift());
//   - a tile can be picked up while the previous move settles (QML beginDrag stops the settle):
//     the tiles still gliding keep their glides, the previously moved tile its scale's way back.
// Across monitors: every monitor's own tiles are one list, in the monitors' order (left to right,
// then top to bottom), and a move across is a reorder of that list. A tile dragged onto another
// monitor's board takes the place of the own tile under the pointer (or the nearest); every tile
// between the two places steps one place towards where it came from, the first or last of a
// board onto the neighbouring board, so each board keeps its number of tiles. While dragging the
// tiles glide there (200 ms, the reorder's glide); one that changes boards slides off its board by
// the edge towards the other monitor and onto the other from its facing edge (a ghost: the
// workspace as its tile, on a board it is not on yet). The far board draws the dragged tile under
// the pointer (dimmed where it is refused). After the commit every tile glides from where it was
// drawn into its new place (a settle). Shift+Alt+Left/Right sends the selected tile to the first
// own place of the monitor to the right, or the last of the one to the left. The commit (runCross,
// a tracked doLater): the JSON first, then, each step checked and undone in reverse if a later one
// fails: a monitor whose shown workspace changes boards shows another of its own first (a
// workspace moved away while shown makes Hyprland create a stray one in its place), every
// workspace that moves goes under a temporary id, the ones that change boards onto their new
// monitor (hidden, so the views stay; their windows laid out there at once), then each takes the
// id of its new place; a monitor whose shown workspace left shows the one now in its place.
// Refused: a guest, a merged id on the way, a placeholder or a dragged workspace with no windows,
// or a shown empty workspace that would change boards (Hyprland drops an empty one once hidden).
// A drop of a refused move glides home.
//
// Not movable and never targets: guests (other blocks' workspaces shown on this board) and the ids
// Omarchy recorded as merged ($XDG_STATE_HOME/omarchy/monitors/workspaces-merged, read-only, at
// the start of each move); a move that would shift a merged id is not a target either. A refused
// press does not lift and stays a click candidate: released on the same tile it switches there.
//
// Commit (a tracked doLater, never inside a render stage): the board must still be the one the
// move started on; workspace-backgrounds.json is re-keyed first (atomic, unknown fields kept), then
// each existing workspace on the way is renamed with Config::Actions::changeWorkspaceID: chains
// that end at a free id from their free end, each cycle through one free temporary id. Any failed
// step rolls the done steps back in reverse and restores the JSON. On success the plugin's own
// id-keyed state follows (selection, previous selection, big tile, wallpaper assets), and the
// tiles' glides are re-keyed from their old index k to their new one slotFor(k), so nothing moves
// on screen at the renames (placeholders are keyed by their new id the same way). A monitor whose
// active workspace got a new id shows the wallpaper texture in its active tile from that frame on,
// and a close is held past bfcavaco.background's slide (the M1 cover, §9.4).
//
// A close never commits: a drag or a queued commit is dropped and the tiles glide home during
// CLOSING (no snap); a move that already settles (committed, or nothing to commit) glides on. The
// move ends when its glides are done, or at CLOSED. Every cancel, lock, unload, monitor change and
// config reload ends a move at once without a commit (a pending commit is dropped). The press's
// release stays taken (input.cpp), so no client ever sees it.
#pragma once

#include "common.hpp"
#include "anim.hpp"
#include "model.hpp"

OMASPACES_NS {
    struct SPress;
    struct SMonFrame;

    struct SReorder {
        enum class EPhase : uint8_t {
            IDLE,   // no move
            DRAG,   // a tile follows the pointer
            SETTLE, // released (or Shift+arrows): gliding into place, the commit queued or done
        };
        EPhase    phase = EPhase::IDLE;
        MONITORID mon   = MONITOR_INVALID;
        int       from = -1, to = -1; // board indices of the move (QML orderFrom, orderTo)
        int       moving = -1;        // the moving tile's index in the board now: from, then to after the commit
        bool      byKey = false;      // Shift+arrows (no lift)
        bool      pending = false;    // the commit is queued
        bool      committed = false;  // the renames are done: the board is in the new order

        // The board the move was planned on (index -> id, workspace): any other composition ends it.
        int                                    n = 0, blockEnd = 0;
        std::array<WsNum, kMaxTiles>           ids{};
        std::array<PHLWORKSPACEREF, kMaxTiles> refs;
        std::array<bool, kMaxTiles>            fixed{}; // merged ids (never renumbered)

        Vector2D                               press;   // global, where the button went down
        Vector2D                               pointer; // global, the latest position
        SAnim                                  lift;    // the moving tile's scale
        int                                    prevMoving = -1; // a superseded move's tile (a pick-up while it settled) ...
        SAnim                                  prevScale;       // ... and what is left of its lift: added to its own zoom, to 0
        float                                  natural = 1; // its own zoom as planFrame draws it (the scale it returns to)
        std::array<SAnim, kMaxTiles>           dx, dy;  // per board index: offset from its grid place (logical px)
        Hyprutils::Animation::CBezierCurve     glide;   // 0.23,1,0.32,1
        std::string                            cursorShape = "default"; // the shape set last (setCursor) ...
        uint64_t                               cursorTake  = 0;         // ... during this take (g->input.takes)
        std::optional<Time::steady_tp>         coverUntil; // hold a close until bfcavaco.background's slide is over

        UP<SEventLoopDoLaterLock>              commitLater, abortLater;

        // Across monitors: the dragged tile over another monitor's board (DRAG), and a move to it
        // queued by a drop or Shift+Alt+Left/Right (SETTLE, cross). The tile leaves its own board
        // (the later ones close up) and goes in at place crossTo of the other (the later ones
        // move up one); the boards' ids are renumbered as a reorder's are.
        MONITORID                              over   = MONITOR_INVALID;
        int                                    overTo = -1;
        bool                                   overOk = false;
        Vector2D                               grab;  // where in the tile it was picked up (0..1 of its size)
        // The other boards' glides (every monitor's own tiles are one list, in the monitors' order):
        // per board index, as r.dx/r.dy on the move's own board; kept until home.
        struct SCrossBoard {
            MONITORID                    mon = MONITOR_INVALID;
            int                          n   = 0;
            std::array<WsNum, kMaxTiles> ids{};
            std::array<SAnim, kMaxTiles> dx, dy;
        };
        std::vector<SCrossBoard>               boards;
        // A tile drawn on a board it is not on: coming in from the edge towards the monitor it
        // comes from (to place `at`), or, after the commit, leaving its old board by that edge.
        struct SGhost {
            MONITORID       mon = MONITOR_INVALID;
            WsNum           id  = 0;
            PHLWORKSPACEREF ws;
            int             at = 0;
            Vector2D        edge; // the offset beyond the edge it comes in from or leaves by
            SAnim           dx, dy;
            bool            leaving = false; // dropped once there
        };
        std::vector<SGhost>                    ghosts;
        bool                                   cross    = false;
        MONITORID                              crossMon = MONITOR_INVALID;
        int                                    crossTo  = -1;
        // The boards the move across was planned on (monitor, then each tile's id and workspace).
        std::vector<std::pair<MONITORID, std::vector<std::pair<WsNum, PHLWORKSPACEREF>>>> crossSnap;

        // counters (dump, tests)
        uint64_t    drags = 0, drops = 0, cancels = 0, aborts = 0, commits = 0, failures = 0, shifts = 0, refused = 0, renames = 0, rollbacks = 0, crosses = 0;
        std::string last = "-"; // the last commit's result
    };

    namespace reorder {
        // Load: the glide curve.
        void init();

        // input.cpp, pointer motion while held: a press that just went past the click threshold.
        enum class EPickup : uint8_t {
            DRAGGED, // picked up, or not a pick-up at all (M1's rule: a dragged press is no click)
            REFUSED, // a tile reorder refuses (a guest, a merged id): no lift, still a click candidate
            LATER,   // the previous move's commit is queued: try again at the next motion
        };
        EPickup pressDragged(const SPress& press);

        // The drag's motion. True while a move is under way (no hover).

        bool pointerMoved(const Vector2D& global);

        // input.cpp, the left button's release while dragging: drop (commit when the place changed).
        // False if no drag was under way (the release is then M1's).
        bool release(const Vector2D& global);

        // Escape while dragging: the tiles glide back, the overview stays OPEN.
        void cancel(const char* why);

        // Shift+arrows: move the selected tile one place (dx) or one row (dy).
        void shift(int dx, int dy);

        // Shift+Alt+Left/Right: move the selected tile across to the neighbouring monitor, as one
        // list: to its first own place going right, its last going left (dir -1 left, 1 right,
        // by the monitors' positions).
        void shiftMonitor(int dir);

        // Ends any move at once, without a commit (a queued one is dropped). Safe in any context:
        // it only changes our state.
        void abort(const char* why);

        // A close starts (beginClose): drops a drag or a queued commit (the tiles glide home), lets
        // a settling move glide on, and returns the cover the last commit needs.
        std::optional<Time::steady_tp> onClose();

        // CLOSED (state.cpp finish): whatever still glides ends. Not an abort.
        void onClosed();

        // Unload: abort and drop the tracked doLaters.
        void exit() noexcept;

        // input.cpp, pointer motion in OPEN with no move under way: the open hand over a tile
        // (it can be picked up), the arrow elsewhere (Service.qml:2071).
        void hoverCursor(bool overTile);

        bool dragging(); // DRAG
        bool busy();     // DRAG or SETTLE

        // planFrame's post-pass for mon: the offsets, the moving tile's box and scale, and the
        // moving tile drawn last. Only state of ours changes here.
        void applyToPlan(const PHLMONITOR& mon, SMonFrame& f, Time::steady_tp t);

        // One line for dump().
        std::string describe();
    }
}
