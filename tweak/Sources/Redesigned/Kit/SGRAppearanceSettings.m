#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "Settings/SGPageStyle.h"
#import "SGRAccent.h"
#import "SGRGlassLook.h"
#import "Redesigned/Navbar/Navbar.h"
#import "Shared/Navigation/Links.h"
#import "Shared/Navigation/TabIcons.h"
#import "Shared/Fonts/Fonts.h"
#import "SGRHeaderInfo.h"

// The preset is read off the color stored, so the hooks keep the one key they read and a color set before
// presets existed stays in effect: Apple Music's red reads as Apple Music, Spotify's own (-1) as Spotify, and
// any other color as Custom, the redesign's own green when nothing is stored among them. The custom color
// is put aside while a preset is in place, so Custom brings it back.
static NSArray<NSString *> *presets(void) {
    return @[@"Spotify", @"Apple Music", @"Custom"];
}

// A switch where the device has the private APIs legacy glass leans on (SGLegacyGlassAvailable()); where
// it has not, a row that says so, and panes stay a plain blur.
static SGModRow *legacyGlassRow(void) {
    if (SGLegacyGlassAvailable()) {
        NSString *subtitle = [NSString stringWithFormat:SGL(@"An approximation of iOS 26's glass for the navbar and round buttons, on iOS %@."),
                              UIDevice.currentDevice.systemVersion];
        SGModRow *row = SGOptionRow(@"Legacy Liquid Glass", subtitle, SGKeyLegacyGlass);
        row.subtitleTranslated = YES;
        // Every pane is made one way or the other at launch (SGUseLegacyGlass), so a change waits for the restart, as
        // Redesigned UI's does.
        row.changed = ^(BOOL on) {
            SGOfferRestart(on ? @"The glass takes over when Spotify starts again. Spotify closes now; open it again to see it."
                              : @"The plain blur comes back when Spotify starts again. Spotify closes now; open it again to see it.");
        };
        return SGWithSymbol(row, @"cube.transparent");
    }
    NSString *reason = [NSString stringWithFormat:SGL(@"This phone (iOS %@) doesn't have the private APIs it leans on, so glass panes stay a plain blur."), UIDevice.currentDevice.systemVersion];
    SGModRow *row = SGStatActionRow(@"Legacy Liquid Glass", nil, ^NSString *{ return @"Unavailable"; }, ^{
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"Legacy Liquid Glass") message:reason preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:SGL(@"OK") style:UIAlertActionStyleCancel handler:nil]];
        [SGTopController() presentViewController:alert animated:YES completion:nil];
    });
    return SGWithSymbol(row, @"cube.transparent");
}

static NSInteger preset(void) {
    NSInteger rgb = SGInt(SGRKeyAccent, SGRDefaultAccent);
    if (rgb < 0 || rgb > 0xFFFFFF) return 0;
    return rgb == SGAppleMusicRed ? 1 : 2;
}

static void choosePreset(NSInteger index) {
    if (preset() == 2) SGSetInt(SGRKeyAccentCustom, SGRAccentRGB());
    NSInteger custom = SGInt(SGRKeyAccentCustom, SGRDefaultAccent);
    if (custom < 0 || custom > 0xFFFFFF) custom = SGRDefaultAccent;
    SGSetInt(SGRKeyAccent, index == 0 ? -1 : index == 1 ? SGAppleMusicRed : custom);
}

// Reuse the existing tab composer and native actions. An absent destination is omitted,
// rather than disguising an unrelated screen as Radio or New.
static void applyMusicAppearance(void) {
    SGSetEnabled(@"spotifyglass.redesign.musicAppearance", YES);
    NSMutableArray *layout = [NSMutableArray array], *apart = [NSMutableArray array];
    NSArray *stock = SGRNavbarStock();
    NSMutableSet *used = [NSMutableSet set];
    // The legacy New Releases page does not load on 9.1.90; New uses Spotify search.
    NSArray *destinations = @[
        @[@"Home", @"Home", @"spotify:home", @"house"],
        @[@"New", @"", @"spotify:search:new%20releases", @"square.grid.2x2"],
        @[@"Radio", @"", @"spotify:radio", @"dot.radiowaves.left.and.right"],
        @[@"Library", @"Your Library", @"spotify:collection", @"books.vertical"],
        @[@"Search", @"Search", @"spotify:search", @"magnifyingglass"]
    ];
    for (NSArray *destination in destinations) {
        NSString *title = destination[0], *stockName = destination[1], *uri = destination[2];
        BOOL native = stockName.length && [stock containsObject:stockName];
        if (!native && SGSpotifyURIRoute([NSURL URLWithString:uri], NULL) != SGLinkRouteOpens) continue;
        NSString *ident = native ? stockName : [@"music." stringByAppendingString:title.lowercaseString];
        NSMutableDictionary *entry = [@{SGRNavbarID:ident, SGRNavbarTitle:title,
            SGRNavbarIcon:destination[3], SGRNavbarIconSet:SGTabIconSetSymbols} mutableCopy];
        if (!native) entry[SGRNavbarURI] = uri;
        [layout addObject:entry];
        if (native) [used addObject:stockName];
    }
    // Keep Spotify's internal tab order and indices intact; only their presentation is changed.
    for (NSString *ident in stock) if (![used containsObject:ident])
        [layout addObject:@{SGRNavbarID:ident, SGRNavbarTitle:ident, SGRNavbarHidden:@YES}];
    if (layout.count) {
        SGRSetNavbarLayout(layout);
        SGRSetNavbarSplit(apart);
        SGSetEnabled(SGRKeyNavbar, YES);
        SGSetEnabled(SGRKeyNavbarHideLabels, NO);
        SGSetEnabled(SGRKeyNavbarMinimize, YES);
    }
    SGSetInt(SGRKeyAccent, SGAppleMusicRed);
    SGSetInt(SGKeyAppFont, SGAppFontSystem);
    SGSetEnabled(@"spotifyglass.redesign.home.hide.shortcuts", YES);
    SGSetEnabled(@"spotifyglass.redesign.home.hide.dj", YES);
    SGSetEnabled(@"spotifyglass.redesign.home.previews", NO);
    SGSetEnabled(@"spotifyglass.redesign.home.songSuggestions", NO);
    SGSetInt(@"spotifyglass.redesign.player.background", 0); // soft, still artwork blur
    SGSetEnabled(@"spotifyglass.redesign.player.followsCover", NO);
    SGSetEnabled(@"spotifyglass.redesign.lyrics.autoHide", YES);
    SGRRefreshTabBar();
    SGRestartSpotify();
}

// The redesign's rows of the Appearance page (App/Pages.m): the preset from a menu, then the color in effect,
// which opens the picker; a color stored from there is Custom. AMOLED has no row: the redesign is always black.
NSArray<SGModRow *> *SGRAppearanceRows(void) {
    SGModRow *menu = SGMenuRow(@"Accent color preset", presets(), ^NSString *{ return presets()[(NSUInteger)preset()]; },
                               ^(NSInteger index) { choosePreset(index); });
    SGModRow *colour = SGStatActionRow(@"Accent color", nil, ^NSString *{ return [NSString stringWithFormat:@"#%06lX", (long)SGRAccentRGB()]; }, ^{
        SGPickColor(SGL(@"Accent color"), SGRAccentRGB(), ^(NSInteger rgb) {
            SGSetInt(SGRKeyAccent, rgb);
            SGSetInt(SGRKeyAccentCustom, rgb);
        });
    });
    colour.swatch = ^UIColor *{ return SGColorRGB(SGRAccentRGB()); };
    NSMutableArray<SGModRow *> *rows = [@[
        SGWithSymbol(SGActionRow(@"Use Music appearance", @"Music colors, type and navigation. Restarts the app.", ^{ applyMusicAppearance(); }), @"music.note"),
        SGWithSymbol(menu, @"paintpalette"),
        SGWithSymbol(colour, @"eyedropper"),
        SGWithSymbol(SGOptionRow(@"Plain checkmark", @"A saved song's tick without its circle, in the accent", SGRKeyPlainCheck), @"checkmark"),
        SGWithSymbol(SGSwitchRow(@"Full bleed covers", @"Album and playlist covers across the top. Off, a square cover; "
                                 @"an animated cover still fills the top", SGRKeyFullBleedCovers), @"photo"),
    ] mutableCopy];
    // From iOS 26 the system draws the glass itself, so the switch gets no row.
    if (SGBelowiOS26()) [rows addObject:legacyGlassRow()];
    return rows;
}

SGModSection *SGRGlassSection(void) {
    if (SGBelowiOS26()) return nil;
    NSArray<NSString *> *styles = @[@"Regular", @"Clear"];
    SGModRow *style = SGMenuRow(@"Glass", styles, ^NSString *{ return styles[SGRGlassStyle()]; },
                                ^(NSInteger index) { SGSetInt(SGRKeyGlassStyle, index); });
    return SGNotedSection(@"Liquid Glass", @[
        SGWithSymbol(style, @"circle.lefthalf.filled"),
        SGWithSymbol(SGOptionRow(@"Tint glass", @"A light tint of the accent color", SGRKeyGlassTint), @"drop"),
        SGWithSymbol(SGOptionRow(@"Glass reacts to touch", @"The skip and Add to Queue notices swell and shimmer under a finger", SGRKeyGlassTouch), @"hand.tap"),
    ], @"Clear lets more of the page through. It can make text harder to read. The tab bar keeps the system's glass. These apply after Spotify is restarted.");
}
