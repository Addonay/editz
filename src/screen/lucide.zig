//! Icons from Lucide (https://lucide.dev), as SVG shapes in a 24 by 24 box that
//! are drawn with a line of width 2.
//!
//! ISC License
//!
//! Copyright (c) 2026 Lucide Icons and Contributors
//!
//! Permission to use, copy, modify, and/or distribute this software for any
//! purpose with or without fee is hereby granted, provided that the above
//! copyright notice and this permission notice appear in all copies.
//!
//! THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
//! WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
//! MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
//! ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
//! WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
//! ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
//! OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
//!
//! ---
//!
//! The following Lucide icons are derived from the Feather project:
//!
//! airplay, alert-circle, alert-octagon, alert-triangle, aperture, arrow-down-circle, arrow-down-left, arrow-down-right, arrow-down, arrow-left-circle, arrow-left, arrow-right-circle, arrow-right, arrow-up-circle, arrow-up-left, arrow-up-right, arrow-up, at-sign, calendar, cast, check, chevron-down, chevron-left, chevron-right, chevron-up, chevrons-down, chevrons-left, chevrons-right, chevrons-up, circle, clipboard, clock, code, columns, command, compass, corner-down-left, corner-down-right, corner-left-down, corner-left-up, corner-right-down, corner-right-up, corner-up-left, corner-up-right, crosshair, database, divide-circle, divide-square, dollar-sign, download, external-link, feather, frown, hash, headphones, help-circle, info, italic, key, layout, life-buoy, link-2, link, loader, lock, log-in, log-out, maximize, meh, minimize, minimize-2, minus-circle, minus-square, minus, monitor, moon, more-horizontal, more-vertical, move, music, navigation-2, navigation, octagon, pause-circle, percent, plus-circle, plus-square, plus, power, radio, rss, search, server, share, shopping-bag, sidebar, smartphone, smile, square, table-2, tablet, target, terminal, trash-2, trash, triangle, tv, type, upload, x-circle, x-octagon, x-square, x, zoom-in, zoom-out
//!
//! The MIT License (MIT) (for the icons listed above)
//!
//! Copyright (c) 2013-present Cole Bemis
//!
//! Permission is hereby granted, free of charge, to any person obtaining a copy
//! of this software and associated documentation files (the "Software"), to deal
//! in the Software without restriction, including without limitation the rights
//! to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
//! copies of the Software, and to permit persons to whom the Software is
//! furnished to do so, subject to the following conditions:
//!
//! The above copyright notice and this permission notice shall be included in all
//! copies or substantial portions of the Software.
//!
//! THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
//! IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
//! FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
//! AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
//! LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
//! OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
//! SOFTWARE.

pub const Sym = enum {
    // From Zed (assets/icons/zed_predict*.svg), not Lucide.
    zeta,
    zeta_off,
    zeta_error,
    zeta_down,
    zeta_up,
    search,
    close,
    down,
    right,
    up,
    left,
    check,
    reset,
    gear,
    plus,
    minus,
    maximize,
    pencil,
    trash,
    flip,
    palette,
    code,
    folder,
    folder_open,
    folder_plus,
    file,
    file_plus,
    file_text,
    window,
    branch,
    compare,
    commit,
    file_git,
    copy,
    person,
    bolt,
    warning,
    failure,
    info,
    keyboard,
    sliders,
    refresh,
    restart,
    layers,
    play,
    play_all,
    terminal,
    split,
    stop,
    loader,
    clock,
    eye,
    panel_left,
    panel_right,
    tree,
    text,
    image,
    table,
    notebook,
    scroll,
    power,
    package,
    function,
    variable,
    box,
    key,
    pi,
    tag,
    list,
    replace,
    replace_all,
    replace_next,
    history,
    file_ignored,
    new_window,
    text_quote,
    text_select,
    case,
    arrow_up,
    arrow_down,
    ellipsis,
    bulb,
    map,
    circle_check,
    snippet,
    word,
    blocks,
    download,
    lock,
    broom,
    command,
    python,
    arrow_left,
    up_down,
    out,
    filter,
    collapse,
    record,
    link,
    arrow_right,
    dot,
    play_fill,
    /// The arrows beside code that can be folded: thinner than the others.
    fold_open,
    fold_shut,
};

pub fn shapes(s: Sym) []const u8 {
    return switch (s) {
        .zeta => "<g transform='scale(1.5)' stroke-width='1.2'><path d='M7.5 8.9V11C5.43097 11 4.56903 11 2.5 11V10.4L7.5 5.6V5H2.5V7.1'/><path d='M12 5L14 8L12 11'/><path d='M10 6.5L11 8L10 9.5'/></g>",
        .zeta_off => "<g transform='scale(1.5)' fill='currentColor' stroke='none' fill-rule='evenodd'><path opacity='0.6' d='M6.75 9.31247L8.25 10.5576V11.75H1.75V10.0803L4.49751 7.44273L5.65909 8.40693L3.73923 10.25H6.75V9.31247ZM8.25 5.85739V4.25H6.31358L8.25 5.85739ZM1.75 5.16209V7.1H3.25V6.4072L1.75 5.16209Z'/><path opacity='0.6' d='M10.9624 9.40853L11.9014 8L10.6241 6.08397L9.37598 6.91603L10.0986 8L9.80184 8.44518L10.9624 9.40853Z'/><path opacity='0.6' d='M12.8936 11.0116L14.9014 8L12.6241 4.58397L11.376 5.41603L13.0986 8L11.7331 10.0483L12.8936 11.0116Z'/><path d='M14.1225 13.809C14.0341 13.9146 13.877 13.9289 13.7711 13.8409L1.19311 3.40021C1.08659 3.31178 1.07221 3.15362 1.16104 3.04743L1.87752 2.19101C1.96588 2.0854 2.123 2.07112 2.22895 2.15906L14.8069 12.5998C14.9134 12.6882 14.9278 12.8464 14.839 12.9526L14.1225 13.809Z'/></g>",
        .zeta_error => "<g transform='scale(1.5)' stroke-width='1.2'><path opacity='0.6' d='M7.5 8.9V11C5.43097 11 4.56903 11 2.5 11V10.4L7.5 5.6V5H2.5V7.1'/><path d='M14 8L10 12M14 12L10 8'/></g>",
        .zeta_down => "<g transform='scale(1.5)' stroke-width='1.2'><path d='M7.5 8.9V11C5.43097 11 4.56903 11 2.5 11V10.4L7.5 5.6V5H2.5V7.1'/><path d='M15 9.33333L14.5 9.66667L12.5 11L10.5 9.66667L10 9.33333'/><path d='M12.5 11V4.5'/></g>",
        .zeta_up => "<g transform='scale(1.5)' stroke-width='1.2'><path d='M7.5 8.9V11C5.43097 11 4.56903 11 2.5 11V10.4L7.5 5.6V5H2.5V7.1'/><path d='M10 6.66667L10.5 6.33333L12.5 5L14.5 6.33333L15 6.66667'/><path d='M12.5 11V5'/></g>",
        .up_down => "<path d='m7 15 5 5 5-5'/><path d='m7 9 5-5 5 5'/>",
        .out => "<path d='M7 7h10v10'/><path d='M7 17 17 7'/>",
        .filter => "<path d='M2 5h20'/><path d='M6 12h12'/><path d='M9 19h6'/>",
        .collapse => "<path d='m7 20 5-5 5 5'/><path d='m7 4 5 5 5-5'/>",
        .record => "<circle cx='12' cy='12' r='9'/><circle cx='12' cy='12' r='3' fill='currentColor'/>",
        .link => "<path d='M9 17H7A5 5 0 0 1 7 7h2'/><path d='M15 7h2a5 5 0 1 1 0 10h-2'/><path d='M8 12h8'/>",
        .search => "<path d='m21 21-4.34-4.34'/><circle cx='11' cy='11' r='8'/>",
        .close => "<path d='M18 6 6 18'/><path d='m6 6 12 12'/>",
        .down => "<path d='m6 9 6 6 6-6'/>",
        .fold_open => "<path stroke-width='1.8' d='M6.2 9.7L12 15.3L17.8 9.7'/>",
        .fold_shut => "<path stroke-width='1.8' d='M9.7 6.2L15.3 12L9.7 17.8'/>",
        .right => "<path d='m9 18 6-6-6-6'/>",
        .up => "<path d='m18 15-6-6-6 6'/>",
        .left => "<path d='m15 18-6-6 6-6'/>",
        .check => "<path d='M20 6 9 17l-5-5'/>",
        .reset => "<path d='M9 14 4 9l5-5'/><path d='M4 9h10.5a5.5 5.5 0 0 1 5.5 5.5a5.5 5.5 0 0 1-5.5 5.5H11'/>",
        .gear => "<path d='M9.671 4.136a2.34 2.34 0 0 1 4.659 0 2.34 2.34 0 0 0 3.319 1.915 2.34 2.34 0 0 1 2.33 4.033 2.34 2.34 0 0 0 0 3.831 2.34 2.34 0 0 1-2.33 4.033 2.34 2.34 0 0 0-3.319 1.915 2.34 2.34 0 0 1-4.659 0 2.34 2.34 0 0 0-3.32-1.915 2.34 2.34 0 0 1-2.33-4.033 2.34 2.34 0 0 0 0-3.831A2.34 2.34 0 0 1 6.35 6.051a2.34 2.34 0 0 0 3.319-1.915'/><circle cx='12' cy='12' r='3'/>",
        .plus => "<path d='M5 12h14'/><path d='M12 5v14'/>",
        .minus => "<path d='M5 12h14'/>",
        .maximize => "<path d='M8 3H5a2 2 0 0 0-2 2v3'/><path d='M21 8V5a2 2 0 0 0-2-2h-3'/><path d='M3 16v3a2 2 0 0 0 2 2h3'/><path d='M16 21h3a2 2 0 0 0 2-2v-3'/>",
        .pencil => "<path d='M21.174 6.812a1 1 0 0 0-3.986-3.987L3.842 16.174a2 2 0 0 0-.5.83l-1.321 4.352a.5.5 0 0 0 .623.622l4.353-1.32a2 2 0 0 0 .83-.497z'/><path d='m15 5 4 4'/>",
        .trash => "<path d='M10 11v6'/><path d='M14 11v6'/><path d='M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6'/><path d='M3 6h18'/><path d='M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2'/>",
        .flip => "<path d='M8 3 4 7l4 4'/><path d='M4 7h16'/><path d='m16 21 4-4-4-4'/><path d='M20 17H4'/>",
        .palette => "<path d='M12 22a1 1 0 0 1 0-20 10 9 0 0 1 10 9 5 5 0 0 1-5 5h-2.25a1.75 1.75 0 0 0-1.4 2.8l.3.4a1.75 1.75 0 0 1-1.4 2.8z'/><circle cx='13.5' cy='6.5' r='.5' fill='currentColor'/><circle cx='17.5' cy='10.5' r='.5' fill='currentColor'/><circle cx='6.5' cy='12.5' r='.5' fill='currentColor'/><circle cx='8.5' cy='7.5' r='.5' fill='currentColor'/>",
        .code => "<path d='m16 18 6-6-6-6'/><path d='m8 6-6 6 6 6'/>",
        .folder => "<path d='M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z'/>",
        .folder_open => "<path d='m6 14 1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2'/>",
        .folder_plus => "<path d='M12 10v6'/><path d='M9 13h6'/><path d='M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z'/>",
        .file => "<path d='M6 22a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h8a2.4 2.4 0 0 1 1.704.706l3.588 3.588A2.4 2.4 0 0 1 20 8v12a2 2 0 0 1-2 2z'/><path d='M14 2v5a1 1 0 0 0 1 1h5'/>",
        .file_plus => "<path d='M6 22a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h8a2.4 2.4 0 0 1 1.704.706l3.588 3.588A2.4 2.4 0 0 1 20 8v12a2 2 0 0 1-2 2z'/><path d='M14 2v5a1 1 0 0 0 1 1h5'/><path d='M9 15h6'/><path d='M12 18v-6'/>",
        .file_text => "<path d='M6 22a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h8a2.4 2.4 0 0 1 1.704.706l3.588 3.588A2.4 2.4 0 0 1 20 8v12a2 2 0 0 1-2 2z'/><path d='M14 2v5a1 1 0 0 0 1 1h5'/><path d='M10 9H8'/><path d='M16 13H8'/><path d='M16 17H8'/>",
        .window => "<rect x='2' y='4' width='20' height='16' rx='2'/><path d='M10 4v4'/><path d='M2 8h20'/><path d='M6 4v4'/>",
        .branch => "<path d='M15 6a9 9 0 0 0-9 9V3'/><circle cx='18' cy='6' r='3'/><circle cx='6' cy='18' r='3'/>",
        .compare => "<circle cx='18' cy='18' r='3'/><circle cx='6' cy='6' r='3'/><path d='M13 6h3a2 2 0 0 1 2 2v7'/><path d='M11 18H8a2 2 0 0 1-2-2V9'/>",
        .file_git => "<circle cx='7.5' cy='16.5' r='3'/><circle cx='16.5' cy='7.5' r='3'/><circle cx='16.5' cy='7.5' r='1.4'/><path d='M7 5.5L7 12.5'/><path d='M16.5 10.5C16.5 13.8 13.8 16.5 10.5 16.5'/>",
        .copy => "<path d='M10 8L20 8C21.1 8 22 8.9 22 10L22 20C22 21.1 21.1 22 20 22L10 22C8.9 22 8 21.1 8 20L8 10C8 8.9 8.9 8 10 8'/><path d='M4 16C2.9 16 2 15.1 2 14L2 4C2 2.9 2.9 2 4 2L14 2C15.1 2 16 2.9 16 4'/>",
        .person => "<path d='M19 21L19 19C19 16.8 17.2 15 15 15L9 15C6.8 15 5 16.8 5 19L5 21'/><circle cx='12' cy='7' r='4'/>",
        .commit => "<circle cx='12' cy='12' r='3'/><path d='M3 12L9 12'/><path d='M15 12L21 12'/>",
        .bolt => "<path d='M13.5 2.7L5.25 13.5H12l-1.5 7.8L18.75 10.5H12z'/>",
        .warning => "<path d='m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3'/><path d='M12 9v4'/><path d='M12 17h.01'/>",
        .failure => "<circle cx='12' cy='12' r='10'/><path d='m15 9-6 6'/><path d='m9 9 6 6'/>",
        .info => "<circle cx='12' cy='12' r='10'/><path d='M12 16v-4'/><path d='M12 8h.01'/>",
        .keyboard => "<path d='M10 8h.01'/><path d='M12 12h.01'/><path d='M14 8h.01'/><path d='M16 12h.01'/><path d='M18 8h.01'/><path d='M6 8h.01'/><path d='M7 16h10'/><path d='M8 12h.01'/><rect x='2' y='4' width='20' height='16' rx='2'/>",
        .sliders => "<path d='M10 5H3'/><path d='M12 19H3'/><path d='M14 3v4'/><path d='M16 17v4'/><path d='M21 12h-9'/><path d='M21 19h-5'/><path d='M21 5h-7'/><path d='M8 10v4'/><path d='M8 12H3'/>",
        .refresh => "<path d='M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.74 2.74L21 8'/><path d='M21 3v5h-5'/><path d='M21 12a9 9 0 0 1-9 9 9.75 9.75 0 0 1-6.74-2.74L3 16'/><path d='M8 16H3v5'/>",
        .restart => "<path d='M21 12a9 9 0 1 1-9-9c2.52 0 4.93 1 6.74 2.74L21 8'/><path d='M21 3v5h-5'/>",
        .layers => "<path d='M12.83 2.18a2 2 0 0 0-1.66 0L2.6 6.08a1 1 0 0 0 0 1.83l8.58 3.91a2 2 0 0 0 1.66 0l8.58-3.9a1 1 0 0 0 0-1.83z'/><path d='M2 12a1 1 0 0 0 .58.91l8.6 3.91a2 2 0 0 0 1.65 0l8.58-3.9A1 1 0 0 0 22 12'/><path d='M2 17a1 1 0 0 0 .58.91l8.6 3.91a2 2 0 0 0 1.65 0l8.58-3.9A1 1 0 0 0 22 17'/>",
        .play => "<path d='M5 5a2 2 0 0 1 3.008-1.728l11.997 6.998a2 2 0 0 1 .003 3.458l-12 7A2 2 0 0 1 5 19z'/>",
        .play_all => "<path d='M12 6a2 2 0 0 1 3.414-1.414l6 6a2 2 0 0 1 0 2.828l-6 6A2 2 0 0 1 12 18z'/><path d='M2 6a2 2 0 0 1 3.414-1.414l6 6a2 2 0 0 1 0 2.828l-6 6A2 2 0 0 1 2 18z'/>",
        .split => "<rect x='3' y='3' width='18' height='18' rx='2'/><path d='M12 3v18'/>",
        .terminal => "<path d='M4 17l6-6-6-6M12 19h8'/>",
        .stop => "<rect x='3' y='3' width='18' height='18' rx='2'/>",
        .loader => "<path d='M21 12a9 9 0 1 1-6.219-8.56'/>",
        .clock => "<circle cx='12' cy='12' r='10'/><path d='M12 6v6l4 2'/>",
        .eye => "<path d='M2.062 12.348a1 1 0 0 1 0-.696 10.75 10.75 0 0 1 19.876 0 1 1 0 0 1 0 .696 10.75 10.75 0 0 1-19.876 0'/><circle cx='12' cy='12' r='3'/>",
        .panel_left => "<rect x='3' y='3' width='18' height='18' rx='2'/><path d='M9 3v18'/>",
        .panel_right => "<rect x='3' y='3' width='18' height='18' rx='2'/><path d='M15 3v18'/>",
        .tree => "<path d='M20 10a1 1 0 0 0 1-1V6a1 1 0 0 0-1-1h-2.5a1 1 0 0 1-.8-.4l-.9-1.2A1 1 0 0 0 15 3h-2a1 1 0 0 0-1 1v5a1 1 0 0 0 1 1Z'/><path d='M20 21a1 1 0 0 0 1-1v-3a1 1 0 0 0-1-1h-2.9a1 1 0 0 1-.88-.55l-.42-.85a1 1 0 0 0-.92-.6H13a1 1 0 0 0-1 1v5a1 1 0 0 0 1 1Z'/><path d='M3 5a2 2 0 0 0 2 2h3'/><path d='M3 3v13a2 2 0 0 0 2 2h3'/>",
        .text => "<path d='M12 4v16'/><path d='M4 7V5a1 1 0 0 1 1-1h14a1 1 0 0 1 1 1v2'/><path d='M9 20h6'/>",
        .image => "<rect x='3' y='3' width='18' height='18' rx='2'/><circle cx='9' cy='9' r='2'/><path d='m21 15-3.086-3.086a2 2 0 0 0-2.828 0L6 21'/>",
        .table => "<path d='M12 3v18'/><rect x='3' y='3' width='18' height='18' rx='2'/><path d='M3 9h18'/><path d='M3 15h18'/>",
        .notebook => "<path d='M2 6h4'/><path d='M2 10h4'/><path d='M2 14h4'/><path d='M2 18h4'/><rect x='4' y='2' width='16' height='20' rx='2'/><path d='M16 2v20'/>",
        .scroll => "<path d='M15 12h-5'/><path d='M15 8h-5'/><path d='M19 17V5a2 2 0 0 0-2-2H4'/><path d='M8 21h12a2 2 0 0 0 2-2v-1a1 1 0 0 0-1-1H11a1 1 0 0 0-1 1v1a2 2 0 1 1-4 0V5a2 2 0 1 0-4 0v2a1 1 0 0 0 1 1h3'/>",
        .power => "<path d='M12 2v10'/><path d='M18.4 6.6a9 9 0 1 1-12.77.04'/>",
        .package => "<path d='M11 21.73a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16V8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73z'/><path d='M12 22V12'/><path d='M3.29 7 12 12 20.71 7'/><path d='m7.5 4.27 9 5.15'/>",
        .function => "<rect x='3' y='3' width='18' height='18' rx='2'/><path d='M9 17c2 0 2.8-1 2.8-2.8V10c0-2 1-3.3 3.2-3'/><path d='M9 11.2h5.7'/>",
        .variable => "<path d='M8 21s-4-3-4-9 4-9 4-9'/><path d='M16 3s4 3 4 9-4 9-4 9'/><path d='M15 9L9 15'/><path d='M9 9L15 15'/>",
        .box => "<path d='M21 8a2 2 0 0 0-1-1.73l-7-4a2 2 0 0 0-2 0l-7 4A2 2 0 0 0 3 8v8a2 2 0 0 0 1 1.73l7 4a2 2 0 0 0 2 0l7-4A2 2 0 0 0 21 16Z'/><path d='m3.3 7 8.7 5 8.7-5'/><path d='M12 22V12'/>",
        .key => "<path d='M2.586 17.414A2 2 0 0 0 2 18.828V21a1 1 0 0 0 1 1h3a1 1 0 0 0 1-1v-1a1 1 0 0 1 1-1h1a1 1 0 0 0 1-1v-1a1 1 0 0 1 1-1h.172a2 2 0 0 0 1.414-.586l.814-.814a6.5 6.5 0 1 0-4-4z'/><circle cx='16.5' cy='7.5' r='.5' fill='currentColor'/>",
        .pi => "<path d='M9 4L9 20'/><path d='M4 7c0-1.7 1.3-3 3-3h13'/><path d='M18 20c-1.7 0-3-1.3-3-3V4'/>",
        .tag => "<path d='M12.586 2.586A2 2 0 0 0 11.172 2H4a2 2 0 0 0-2 2v7.172a2 2 0 0 0 .586 1.414l8.704 8.704a2.426 2.426 0 0 0 3.42 0l6.58-6.58a2.426 2.426 0 0 0 0-3.42z'/><circle cx='7.5' cy='7.5' r='.5' fill='currentColor'/>",
        .list => "<path d='M3 5h.01'/><path d='M3 12h.01'/><path d='M3 19h.01'/><path d='M8 5h13'/><path d='M8 12h13'/><path d='M8 19h13'/>",
        .replace => "<path d='M14 4a1 1 0 0 1 1-1'/><path d='M15 10a1 1 0 0 1-1-1'/><path d='M21 4a1 1 0 0 0-1-1'/><path d='M21 9a1 1 0 0 1-1 1'/><path d='m3 7 3 3 3-3'/><path d='M6 10V5a2 2 0 0 1 2-2h2'/><rect x='3' y='14' width='7' height='7' rx='1'/>",
        .history => "<path d='M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8'/><path d='M3 3v5h5'/><path d='M12 7v5l4 2'/>",
        .file_ignored => "<path d='M3 5L21 19'/><path d='M6 11.5L6 18.5C6 19.3 6.7 20 7.5 20L16 20'/><path d='M7.5 4L13 4C13.8 4 14.6 4.3 15.2 4.9L17.2 7C17.7 7.6 18 8.4 18 9.2L18 12'/>",
        .new_window => "<path d='M15 3L21 3L21 9'/><path d='M10 14L21 3'/><path d='M18 13L18 19C18 20.1 17.1 21 16 21L5 21C3.9 21 3 20.1 3 19L3 8C3 6.9 3.9 6 5 6L11 6'/>",
        .replace_next => "<path d='M6 4L18 4C19.1 4 20 4.9 20 6L20 8C20 9.1 19.1 10 18 10L6 10C4.9 10 4 9.1 4 8L4 6C4 4.9 4.9 4 6 4'/><path d='M4 17L16 17'/><path d='M12 13L16 17L12 21'/>",
        .text_quote => "<path d='M17 5L3 5'/><path d='M21 12L8 12'/><path d='M21 19L8 19'/><path d='M3 12L3 19'/>",
        .text_select => "<path d='M14 21L15 21'/><path d='M14 3L15 3'/><path d='M19 3C20.1 3 21 3.9 21 5'/><path d='M21 14L21 15'/><path d='M21 19C21 20.1 20.1 21 19 21'/><path d='M21 9L21 10'/><path d='M3 14L3 15'/><path d='M3 9L3 10'/><path d='M5 21C3.9 21 3 20.1 3 19'/><path d='M5 3C3.9 3 3 3.9 3 5'/><path d='M7 12L17 12'/><path d='M7 16L13 16'/><path d='M7 8L15 8'/><path d='M9 21L10 21'/><path d='M9 3L10 3'/>",
        .replace_all => "<path d='M14 14a1 1 0 0 1 1 1v5a1 1 0 0 1-1 1'/><path d='M14 4a1 1 0 0 1 1-1'/><path d='M15 10a1 1 0 0 1-1-1'/><path d='M19 14a1 1 0 0 1 1 1v5a1 1 0 0 1-1 1'/><path d='M21 4a1 1 0 0 0-1-1'/><path d='M21 9a1 1 0 0 1-1 1'/><path d='m3 7 3 3 3-3'/><path d='M6 10V5a2 2 0 0 1 2-2h2'/><rect x='3' y='14' width='7' height='7' rx='1'/>",
        .case => "<path d='m2 16 4.039-9.69a.5.5 0 0 1 .923 0L11 16'/><path d='M22 9v7'/><path d='M3.304 13h6.392'/><circle cx='18.5' cy='12.5' r='3.5'/>",
        .arrow_up => "<path d='m5 12 7-7 7 7'/><path d='M12 19V5'/>",
        .arrow_down => "<path d='M12 5v14'/><path d='m19 12-7 7-7-7'/>",
        .ellipsis => "<circle cx='12' cy='12' r='1'/><circle cx='19' cy='12' r='1'/><circle cx='5' cy='12' r='1'/>",
        .bulb => "<path d='M15 14c.2-1 .7-1.7 1.5-2.5 1-.9 1.5-2.2 1.5-3.5A6 6 0 0 0 6 8c0 1 .2 2.2 1.5 3.5.7.7 1.3 1.5 1.5 2.5'/><path d='M9 18h6'/><path d='M10 22h4'/>",
        .map => "<path d='M14.106 5.553a2 2 0 0 0 1.788 0l3.659-1.83A1 1 0 0 1 21 4.619v12.764a1 1 0 0 1-.553.894l-4.553 2.277a2 2 0 0 1-1.788 0l-4.212-2.106a2 2 0 0 0-1.788 0l-3.659 1.83A1 1 0 0 1 3 19.381V6.618a1 1 0 0 1 .553-.894l4.553-2.277a2 2 0 0 1 1.788 0z'/><path d='M15 5.764v15'/><path d='M9 3.236v15'/>",
        .circle_check => "<circle cx='12' cy='12' r='10'/><path d='m16 9-5.5 5.5L8 12'/>",
        .snippet => "<path d='M12 20h-1a2 2 0 0 1-2-2 2 2 0 0 1-2 2H6'/><path d='M13 8h7a2 2 0 0 1 2 2v4a2 2 0 0 1-2 2h-7'/><path d='M5 16H4a2 2 0 0 1-2-2v-4a2 2 0 0 1 2-2h1'/><path d='M6 4h1a2 2 0 0 1 2 2 2 2 0 0 1 2-2h1'/><path d='M9 6v12'/>",
        .word => "<path d='M15 5h6'/><path d='M15 12h6'/><path d='M3 19h18'/><path d='m3 12 3.553-7.724a.5.5 0 0 1 .894 0L11 12'/><path d='M3.92 10h6.16'/>",
        .blocks => "<path d='M10 22V7a1 1 0 0 0-1-1H4a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-5a1 1 0 0 0-1-1H2'/><rect x='14' y='2' width='8' height='8' rx='1'/>",
        .download => "<path d='M12 15V3'/><path d='M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4'/><path d='m7 10 5 5 5-5'/>",
        .lock => "<rect x='3' y='11' width='18' height='11' rx='2'/><path d='M7 11V7a5 5 0 0 1 10 0v4'/>",
        .broom => "<path d='M21 21H8a2 2 0 0 1-1.42-.587l-3.994-3.999a2 2 0 0 1 0-2.828l10-10a2 2 0 0 1 2.829 0l5.999 6a2 2 0 0 1 0 2.828L12.834 21'/><path d='m5.082 11.09 8.828 8.828'/>",
        .command => "<path d='M15 6v12a3 3 0 1 0 3-3H6a3 3 0 1 0 3 3V6a3 3 0 1 0-3 3h12a3 3 0 1 0-3-3'/>",
        .python => "<path d='M6 22a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h8a2.4 2.4 0 0 1 1.704.706l3.588 3.588A2.4 2.4 0 0 1 20 8v12a2 2 0 0 1-2 2z'/><path d='M14 2v5a1 1 0 0 0 1 1h5'/><path d='M10 12.5 8 15l2 2.5'/><path d='m14 12.5 2 2.5-2 2.5'/>",
        .arrow_left => "<path d='m12 19-7-7 7-7'/><path d='M19 12H5'/>",
        .arrow_right => "<path d='M5 12h14'/><path d='m12 5 7 7-7 7'/>",
        .dot => "<circle cx='12' cy='12' r='5' fill='currentColor'/>",
        .play_fill => "<path fill='currentColor' d='M5 5a2 2 0 0 1 3.008-1.728l11.997 6.998a2 2 0 0 1 .003 3.458l-12 7A2 2 0 0 1 5 19z'/>",
    };
}
