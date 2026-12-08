// SPDX-License-Identifier: MIT
// Daylight DC-1 "Vellum" homescreen defaults for the Plasma Mobile shell.
//
// Installed as an org.kde.plasma.mobileshell update script, so plasmashell
// runs it once per user (recorded in plasmashellrc [Updates] performed),
// both after a fresh default layout and on an existing one.
//
// Folio keeps every setting in the containment's [Folio] group, not
// [General]: FolioSettings reads config().group("Folio") for
// homeScreenRows, homeScreenColumns, showPagesAppLabels,
// showFavoritesAppLabels, delegateIconSize, showFavoritesBarBackground,
// pageTransitionEffect, wallpaperBlurEffect and the favorites/pages JSON.
// The two effects are stored as enum integers:
//   PageTransitionEffect: 0 Slide, 1 Cube, 2 Fade, 3 Stack, 4 Rotation
//   WallpaperBlurEffect:  0 None, 1 Simple, 2 Full (upstream default)
//
// Grid: Folio's rows/columns are portrait values and are swapped in
// landscape. 6 x 4 gives 6 columns x 4 rows on the 1067x800 logical
// landscape view and 4 x 6 in portrait; with 64 px icons every cell keeps
// roughly 100 px of horizontal and 50 px of vertical air around the icon
// and label.

var FOLIO = "org.kde.plasma.mobile.homescreen.folio";
var VELLUM = "file:///usr/share/wallpapers/Vellum/";

// Dock: browser, files, documents, settings. Four entries fit the four
// portrait columns; a fifth overflows the screen edges. Entries whose
// desktop file is missing are dropped by Folio itself (serviceByStorageId).
var DOCK = [
    "chromium.desktop",
    "org.kde.dolphin.desktop",
    "org.gnome.Papers.desktop",
    "org.kde.mobile.plasmasettings.desktop"
];

function isBlank(value) {
    if (value === undefined || value === null) {
        return true;
    }
    var text = String(value).replace(/\s+/g, "");
    return text === "" || text === "[]";
}

function applyWallpaper(d) {
    var plugin = d.wallpaperPlugin;
    if (plugin === "org.kde.image") {
        d.currentConfigGroup = ["Wallpaper", "org.kde.image", "General"];
        var image = String(d.readConfig("Image", ""));
        // Respect a picture the owner chose; replace only stock or empty.
        if (image !== "" && image.indexOf("/wallpapers/Next") === -1 &&
                image.indexOf("/wallpapers/Vellum") === -1) {
            print("dc1-vellum: keeping custom wallpaper " + image);
            return;
        }
    }
    d.wallpaperPlugin = "org.kde.image";
    d.currentConfigGroup = ["Wallpaper", "org.kde.image", "General"];
    d.writeConfig("Image", VELLUM);
}

function applyFolio(d) {
    d.currentConfigGroup = ["Folio"];
    d.writeConfig("homeScreenRows", 6);
    d.writeConfig("homeScreenColumns", 4);
    d.writeConfig("delegateIconSize", 64);
    // Greyscale panel: icons lose their colour cues, so names carry identity.
    d.writeConfig("showPagesAppLabels", true);
    d.writeConfig("showFavoritesAppLabels", true);
    // Flat dock: no translucent bar over the wallpaper.
    d.writeConfig("showFavoritesBarBackground", false);
    d.writeConfig("pageTransitionEffect", 0);
    // Panfrost: never blur the wallpaper behind the app drawer.
    d.writeConfig("wallpaperBlurEffect", 0);

    // Never clobber a user layout: seed the dock only when it is empty.
    if (isBlank(d.readConfig("favorites", ""))) {
        var favorites = [];
        for (var i = 0; i < DOCK.length; i++) {
            favorites.push({ type: "application", storageId: DOCK[i] });
        }
        d.writeConfig("favorites", JSON.stringify(favorites));
    }
}

var all = desktops();
for (var i = 0; i < all.length; i++) {
    var d = all[i];
    try {
        if (d.type !== FOLIO) {
            continue;
        }
        applyWallpaper(d);
        applyFolio(d);
        d.currentConfigGroup = [];
        d.reloadConfig();
    } catch (e) {
        print("dc1-vellum: containment " + d.id + " skipped: " + e);
    }
}
