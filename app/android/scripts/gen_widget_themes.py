#!/usr/bin/env python3
"""
Generate Android desktop widget & native overlay (QuickAsk/QuickPrompt) theme resources:
  - app/android/app/src/main/res/values/widget_themes_colors.xml
  - app/android/app/src/main/res/values-night/widget_themes_colors.xml
  - app/android/app/src/main/res/drawable/wt_{ds,gr,ce,at}_{d,l,s}_*.xml  (348 files)
  - app/android/app/src/main/kotlin/dev/sean/pibuddy_app/WidgetTheme.kt (packs + data class)

Palettes stay aligned with app/lib/tokens.dart (AppColorTheme: deepSpace / graphite / celadon / atelier).
Run from anywhere: `python3 app/android/scripts/gen_widget_themes.py`
"""
import os
import sys

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
ANDROID_MAIN = os.path.normpath(os.path.join(SCRIPT_DIR, '..', 'app', 'src', 'main'))
RES = os.path.join(ANDROID_MAIN, 'res')
KT = os.path.join(ANDROID_MAIN, 'kotlin', 'dev', 'sean', 'pibuddy_app', 'WidgetTheme.kt')


def pressed(c: str, bump: int = 0x0D) -> str:
    return f'#{min(0xFF, int(c[1:3], 16) + bump):02X}{c[3:]}'


BASE = {
    'ds': {
        'd': dict(
            surface='#F5101522', surface2='#1FE6EEFF', border='#21E6EEFF',
            ink='#E6EBF5', ink_muted='#9BA8C4', ink_faint='#8493B3',
            accent='#52B8E8', accent2='#9082F0', accent_ink='#DDF3FF',
            status_ask='#FBBF24', status_running='#52B8E8', status_idle='#34D399', status_offline='#9BA8C4',
            tool_ink='#5CE0C9', tool_bg='#244DC7B2',
            danger='#FCA5A5', danger_bg='#2AF87171', danger_stroke='#55F87171',
            bg_run_start='#F5162442', bg_run_stroke='#4852B8E8',
            bg_ask_start='#F5251E15', bg_ask_stroke='#52FBBF24',
            badge_idle_bg='#2434D399', badge_run_bg='#2652B8E8', badge_ask_bg='#29FBBF24', badge_off_bg='#1FE6EEFF',
            add_bg='#2452B8E8',
            chip_bg='#14E6EEFF', chip_stroke='#24E6EEFF',
            accent_fill='#3352B8E8', accent_stroke='#6652B8E8',
            row_ask_bg='#1CFBBF24', row_run_bg='#1C52B8E8', row_recent_bg='#12E6EEFF',
            handle='#47E6EEFF',
        ),
        'l': dict(
            surface='#F7F4F6FB', surface2='#FFE8EEF7', border='#22111827',
            ink='#111827', ink_muted='#4B5568', ink_faint='#586479',
            accent='#146696', accent2='#5747BE', accent_ink='#0C4A6E',
            status_ask='#9A4606', status_running='#146696', status_idle='#047051', status_offline='#525E73',
            tool_ink='#0B665A', tool_bg='#1A0E7064',
            danger='#B41F1F', danger_bg='#1CBF2424', danger_stroke='#45BF2424',
            bg_run_start='#F7E9F4FC', bg_run_stroke='#52146696',
            bg_ask_start='#F7FEF4E4', bg_ask_stroke='#59A34A08',
            badge_idle_bg='#1C047051', badge_run_bg='#1C146696', badge_ask_bg='#22A34A08', badge_off_bg='#14111827',
            add_bg='#1C146696',
            chip_bg='#0F111827', chip_stroke='#1F111827',
            accent_fill='#24146696', accent_stroke='#59146696',
            row_ask_bg='#1AA34A08', row_run_bg='#17146696', row_recent_bg='#0D111827',
            handle='#33111827',
        ),
    },
    'gr': {
        'd': dict(
            surface='#F5131316', surface2='#1FFFFFFF', border='#22FFFFFF',
            ink='#ECECEF', ink_muted='#A1A1AA', ink_faint='#8A8A94',
            accent='#F56A38', accent2='#FFA478', accent_ink='#FFE3D6',
            status_ask='#FACC15', status_running='#F56A38', status_idle='#34D399', status_offline='#A1A1AA',
            tool_ink='#5CD1B4', tool_bg='#244FB89E',
            danger='#FDA4AF', danger_bg='#2AFB7185', danger_stroke='#55FB7185',
            bg_run_start='#F5261A16', bg_run_stroke='#4DF56A38',
            bg_ask_start='#F5252014', bg_ask_stroke='#52FACC15',
            badge_idle_bg='#2434D399', badge_run_bg='#29F56A38', badge_ask_bg='#29FACC15', badge_off_bg='#1FFFFFFF',
            add_bg='#26F56A38',
            chip_bg='#14FFFFFF', chip_stroke='#24FFFFFF',
            accent_fill='#33F56A38', accent_stroke='#66F56A38',
            row_ask_bg='#1CFACC15', row_run_bg='#1FF56A38', row_recent_bg='#12FFFFFF',
            handle='#47FFFFFF',
        ),
        'l': dict(
            surface='#F7F5F5F3', surface2='#FFEAEAE5', border='#22000000',
            ink='#18181B', ink_muted='#52525B', ink_faint='#5E5E68',
            accent='#B83B10', accent2='#3F3F46', accent_ink='#8A2908',
            status_ask='#945404', status_running='#A3310A', status_idle='#147537', status_offline='#52525B',
            tool_ink='#116952', tool_bg='#1A156F58',
            danger='#B01136', danger_bg='#1CBE123C', danger_stroke='#45BE123C',
            bg_run_start='#F7FCEEE8', bg_run_stroke='#52B83B10',
            bg_ask_start='#F7FDF6E2', bg_ask_stroke='#599A5B06',
            badge_idle_bg='#1C15803D', badge_run_bg='#1FB83B10', badge_ask_bg='#229A5B06', badge_off_bg='#14000000',
            add_bg='#1FB83B10',
            chip_bg='#0F000000', chip_stroke='#1F000000',
            accent_fill='#24B83B10', accent_stroke='#59B83B10',
            row_ask_bg='#1A9A5B06', row_run_bg='#17B83B10', row_recent_bg='#0D000000',
            handle='#33000000',
        ),
    },
    'ce': {
        'd': dict(
            surface='#F50F1816', surface2='#1FE6F5EE', border='#24E6F5EE',
            ink='#E6EFEA', ink_muted='#9CB2A8', ink_faint='#849E92',
            accent='#38CFA0', accent2='#8BA8F0', accent_ink='#D4FAF0',
            status_ask='#FBBF24', status_running='#38CFA0', status_idle='#4ADE80', status_offline='#9CB2A8',
            tool_ink='#E2B87D', tool_bg='#24D4A76A',
            danger='#FCA5A5', danger_bg='#2AF87171', danger_stroke='#55F87171',
            bg_run_start='#F5112822', bg_run_stroke='#4D38CFA0',
            bg_ask_start='#F5241F15', bg_ask_stroke='#52FBBF24',
            badge_idle_bg='#244ADE80', badge_run_bg='#2638CFA0', badge_ask_bg='#29FBBF24', badge_off_bg='#1FE6F5EE',
            add_bg='#2438CFA0',
            chip_bg='#14E6F5EE', chip_stroke='#24E6F5EE',
            accent_fill='#3038CFA0', accent_stroke='#6638CFA0',
            row_ask_bg='#1CFBBF24', row_run_bg='#1C38CFA0', row_recent_bg='#12E6F5EE',
            handle='#47E6F5EE',
        ),
        'l': dict(
            surface='#F7F1F6F3', surface2='#FFE3EDE7', border='#2212211C',
            ink='#12211C', ink_muted='#435A52', ink_faint='#4F675E',
            accent='#0D7054', accent2='#3650A0', accent_ink='#074D39',
            status_ask='#944406', status_running='#0D7054', status_idle='#146E36', status_offline='#4D635B',
            tool_ink='#754816', tool_bg='#1A7E501B',
            danger='#B02525', danger_bg='#1CBE2B2B', danger_stroke='#45BE2B2B',
            bg_run_start='#F7E3F3EC', bg_run_stroke='#520D7054',
            bg_ask_start='#F7FCF3E4', bg_ask_stroke='#599E4B08',
            badge_idle_bg='#1C157539', badge_run_bg='#1C0D7054', badge_ask_bg='#229E4B08', badge_off_bg='#1412211C',
            add_bg='#1C0D7054',
            chip_bg='#0F12211C', chip_stroke='#1F12211C',
            accent_fill='#240D7054', accent_stroke='#590D7054',
            row_ask_bg='#1A9E4B08', row_run_bg='#170D7054', row_recent_bg='#0D12211C',
            handle='#3312211C',
        ),
    },
    'at': {
        'd': dict(
            surface='#F5171411', surface2='#1FF5EEE1', border='#24F5EEE1',
            ink='#EFEAE1', ink_muted='#B3A99A', ink_faint='#998F80',
            accent='#609BF8', accent2='#DF88AE', accent_ink='#DCEBFF',
            status_ask='#F0B43A', status_running='#609BF8', status_idle='#47CF96', status_offline='#B3A99A',
            tool_ink='#6BD4AE', tool_bg='#245CC29E',
            danger='#FCA5A5', danger_bg='#2AF47575', danger_stroke='#55F47575',
            bg_run_start='#F51A202D', bg_run_stroke='#4D609BF8',
            bg_ask_start='#F5272015', bg_ask_stroke='#52F0B43A',
            badge_idle_bg='#2447CF96', badge_run_bg='#26609BF8', badge_ask_bg='#29F0B43A', badge_off_bg='#1FF5EEE1',
            add_bg='#24609BF8',
            chip_bg='#14F5EEE1', chip_stroke='#24F5EEE1',
            accent_fill='#33609BF8', accent_stroke='#66609BF8',
            row_ask_bg='#1CF0B43A', row_run_bg='#1C609BF8', row_recent_bg='#12F5EEE1',
            handle='#47F5EEE1',
        ),
        'l': dict(
            surface='#F7F8F4EC', surface2='#FFEBE4D6', border='#22211D18',
            ink='#211D18', ink_muted='#5C5347', ink_faint='#665C4F',
            accent='#1F4FB2', accent2='#97305E', accent_ink='#143680',
            status_ask='#944D06', status_running='#1F4FB2', status_idle='#156B40', status_offline='#5C5347',
            tool_ink='#12634A', tool_bg='#1A156C51',
            danger='#B02020', danger_bg='#1CBC2626', danger_stroke='#45BC2626',
            bg_run_start='#F7E9EFFA', bg_run_stroke='#521F4FB2',
            bg_ask_start='#F7FDF3E1', bg_ask_stroke='#599A5108',
            badge_idle_bg='#1C176E43', badge_run_bg='#1C1F4FB2', badge_ask_bg='#229A5108', badge_off_bg='#14211D18',
            add_bg='#1C1F4FB2',
            chip_bg='#0F211D18', chip_stroke='#1F211D18',
            accent_fill='#241F4FB2', accent_stroke='#591F4FB2',
            row_ask_bg='#1A9A5108', row_run_bg='#171F4FB2', row_recent_bg='#0D211D18',
            handle='#33211D18',
        ),
    },
}


def build_themes():
    out = {}
    for tid, modes in BASE.items():
        out[tid] = {}
        for m, p in modes.items():
            f = dict(p)
            f['bg_run_end'] = p['surface']
            f['bg_ask_end'] = p['surface']
            f['opt_bg'] = p['surface2']
            f['opt_stroke'] = p['border']
            f['opt_bg_pressed'] = pressed(p['surface2'])
            f['opt_rec_bg'] = p['accent_fill']
            f['opt_rec_stroke'] = p['accent_stroke']
            f['opt_rec_bg_pressed'] = pressed(p['accent_fill'])
            f['chip_bg_pressed'] = pressed(p['chip_bg'])
            f['add_bg_pressed'] = pressed(p['add_bg'])
            f['icon_btn_bg'] = p['chip_bg']
            f['icon_btn_pressed'] = f['chip_bg_pressed']
            f['row_ask_pressed'] = pressed(p['row_ask_bg'])
            f['row_run_pressed'] = pressed(p['row_run_bg'])
            f['row_recent_pressed'] = pressed(p['row_recent_bg'])
            out[tid][m] = f
    return out


def parse_argb(c: str):
    s = c.lstrip('#')
    s = ('FF' + s) if len(s) == 6 else s
    return tuple(int(s[i:i + 2], 16) for i in (0, 2, 4, 6))


def blend(fg: str, bg: str):
    fa, fr, fgr, fb = parse_argb(fg)
    _, br, bgg, bb = parse_argb(bg)
    a = fa / 255
    return (255, round(fr * a + br * (1 - a)), round(fgr * a + bgg * (1 - a)), round(fb * a + bb * (1 - a)))


def lum(rgb):
    _, r, g, b = rgb
    ch = lambda c: (c / 255) / 12.92 if c / 255 <= 0.03928 else (((c / 255) + 0.055) / 1.055) ** 2.4
    return 0.2126 * ch(r) + 0.7152 * ch(g) + 0.0722 * ch(b)


def contrast(a, b):
    l1, l2 = lum(a), lum(b)
    if l1 < l2:
        l1, l2 = l2, l1
    return (l1 + 0.05) / (l2 + 0.05)


def check_wcag(themes):
    worst = 99.0
    for tid, modes in themes.items():
        for m, p in modes.items():
            surf = parse_argb(p['surface'])
            checks = [
                (p['ink'], surf, 7.0),
                (p['ink_muted'], surf, 4.5),
                (p['ink_faint'], surf, 4.5),
                (p['status_ask'], blend(p['badge_ask_bg'], p['surface']), 4.5),
                (p['status_running'], blend(p['badge_run_bg'], p['surface']), 4.5),
                (p['status_idle'], blend(p['badge_idle_bg'], p['surface']), 4.5),
                (p['status_offline'], blend(p['badge_off_bg'], p['surface']), 4.5),
                (p['tool_ink'], blend(p['tool_bg'], p['surface']), 4.5),
                (p['danger'], blend(p['danger_bg'], p['surface']), 4.5),
                (p['accent_ink'], blend(p['opt_rec_bg'], p['surface']), 4.5),
                (p['accent_ink'], blend(p['opt_rec_bg_pressed'], p['surface']), 4.5),
                (p['ink'], blend(p['chip_bg'], p['surface']), 7.0),
                (p['ink'], blend(p['chip_bg_pressed'], p['surface']), 7.0),
                (p['ink'], blend(p['opt_bg_pressed'], p['surface']), 7.0),
            ]
            for fg, bg, req in checks:
                v = contrast(parse_argb(fg), bg)
                worst = min(worst, v)
                if v < req:
                    sys.exit(f'WCAG fail {tid}_{m} {fg} on {bg}: {v:.2f} < {req}')
    print(f'WCAG ok across all 8 palettes (worst={worst:.2f})')


H = '<?xml version="1.0" encoding="utf-8"?>\n'
ADD = 'M19,13h-6v6h-2v-6H5v-2h6V5h2v6h6v2z'
REFRESH = 'M17.65,6.35A7.958,7.958 0,0 0,12 4c-4.42,0 -7.99,3.58 -7.99,8s3.57,8 7.99,8c3.73,0 6.84,-2.55 7.73,-6h-2.08A5.99,5.99 0,0 1,12 18c-3.31,0 -6,-2.69 -6,-6s2.69,-6 6,-6c1.66,0 3.14,0.69 4.22,1.78L13,11h7V4l-2.35,2.35z'


def shape(solid, r, stroke=None, gradient=None):
    g = f'    <gradient android:angle="270" android:startColor="@color/{gradient[0]}" android:endColor="@color/{gradient[1]}" android:type="linear" />\n' if gradient else ''
    s = f'    <solid android:color="@color/{solid}" />\n'
    st = f'    <stroke android:width="1dp" android:color="@color/{stroke}" />\n' if stroke else ''
    return f'{H}<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">\n{g}{s}{st}    <corners android:radius="{r}" />\n</shape>\n'


def inner(solid, r, stroke=None, sw='1dp'):
    s = f'        <shape android:shape="rectangle">\n            <solid android:color="@color/{solid}" />\n'
    if stroke:
        s += f'            <stroke android:width="{sw}" android:color="@color/{stroke}" />\n'
    return s + f'            <corners android:radius="{r}" />\n        </shape>\n'


def oval(solid):
    return f'        <shape android:shape="oval">\n            <solid android:color="@color/{solid}" />\n        </shape>\n'


def selector(items):
    out = f'{H}<selector xmlns:android="http://schemas.android.com/apk/res/android">\n'
    for state, body in items:
        out += f'    <item android:{state}>\n{body}    </item>\n' if state else f'    <item>\n{body}    </item>\n'
    return out + '</selector>\n'


def dot(c):
    return f'{H}<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="oval">\n    <solid android:color="@color/{c}" />\n</shape>\n'


def vec(c, path):
    return f'{H}<vector xmlns:android="http://schemas.android.com/apk/res/android" android:width="18dp" android:height="18dp" android:viewportWidth="24" android:viewportHeight="24">\n    <path android:fillColor="@color/{c}" android:pathData="{path}" />\n</vector>\n'


def drawables_for(p):
    return {
        'bg': shape(f'{p}_surface', '24dp', f'{p}_border'),
        'bg_running': shape(f'{p}_surface', '24dp', f'{p}_bg_run_stroke', (f'{p}_bg_run_start', f'{p}_bg_run_end')),
        'bg_ask': shape(f'{p}_surface', '24dp', f'{p}_bg_ask_stroke', (f'{p}_bg_ask_start', f'{p}_bg_ask_end')),
        'badge_idle': shape(f'{p}_badge_idle_bg', '999dp'),
        'badge_running': shape(f'{p}_badge_run_bg', '999dp'),
        'badge_ask': shape(f'{p}_badge_ask_bg', '999dp'),
        'badge_offline': shape(f'{p}_badge_off_bg', '999dp'),
        'dot_idle': dot(f'{p}_status_idle'),
        'dot_running': dot(f'{p}_status_running'),
        'dot_ask': dot(f'{p}_status_ask'),
        'dot_offline': dot(f'{p}_status_offline'),
        'add_btn_bg': selector([('state_pressed="true"', oval(f'{p}_add_bg_pressed')), ('', oval(f'{p}_add_bg'))]),
        'icon_btn_bg': selector([('state_pressed="true"', oval(f'{p}_icon_btn_pressed')), ('', oval(f'{p}_icon_btn_bg'))]),
        'chip_bg': selector([('state_pressed="true"', inner(f'{p}_chip_bg_pressed', '12dp')), ('', inner(f'{p}_chip_bg', '12dp'))]),
        'danger_bg': selector([('state_pressed="true"', inner(f'{p}_danger_bg', '12dp', f'{p}_danger_stroke')), ('', inner(f'{p}_danger_bg', '12dp', f'{p}_danger_stroke'))]),
        'tool_pill_bg': shape(f'{p}_tool_bg', '8dp'),
        'running_bar': f'{H}<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">\n    <gradient android:angle="0" android:endColor="@color/{p}_accent2" android:startColor="@color/{p}_status_running" android:type="linear" />\n    <corners android:radius="999dp" />\n</shape>\n',
        'opt_bg': selector([('state_pressed="true"', inner(f'{p}_opt_bg_pressed', '14dp', f'{p}_opt_stroke')), ('', inner(f'{p}_opt_bg', '14dp', f'{p}_opt_stroke'))]),
        'opt_rec_bg': selector([('state_pressed="true"', inner(f'{p}_opt_rec_bg_pressed', '14dp', f'{p}_opt_rec_stroke')), ('', inner(f'{p}_opt_rec_bg', '14dp', f'{p}_opt_rec_stroke'))]),
        'row_ask_bg': selector([('state_pressed="true"', inner(f'{p}_row_ask_pressed', '12dp')), ('', inner(f'{p}_row_ask_bg', '12dp'))]),
        'row_run_bg': selector([('state_pressed="true"', inner(f'{p}_row_run_pressed', '12dp')), ('', inner(f'{p}_row_run_bg', '12dp'))]),
        'row_recent_bg': selector([('state_pressed="true"', inner(f'{p}_row_recent_pressed', '12dp')), ('', inner(f'{p}_row_recent_bg', '12dp'))]),
        'ic_add': vec(f'{p}_accent', ADD),
        'ic_refresh': vec(f'{p}_ink_muted', REFRESH),
        'quick_card_bg': shape(f'{p}_surface', '24dp', f'{p}_border'),
        'handle_bg': shape(f'{p}_handle', '999dp'),
        'input_bg': shape(f'{p}_opt_bg', '14dp', f'{p}_opt_stroke'),
        'send_bg': selector([('state_enabled="false"', inner(f'{p}_chip_bg', '16dp')), ('state_pressed="true"', inner(f'{p}_opt_rec_bg_pressed', '16dp', f'{p}_opt_rec_stroke')), ('', inner(f'{p}_opt_rec_bg', '16dp', f'{p}_opt_rec_stroke'))]),
        'target_bg': selector([('state_pressed="true"', inner(f'{p}_chip_bg_pressed', '14dp')), ('state_selected="true"', inner(f'{p}_opt_rec_bg', '14dp', f'{p}_accent', '1.5dp')), ('', inner(f'{p}_chip_bg', '14dp', f'{p}_chip_stroke'))]),
    }


DRAW_FIELDS = [
    'bg', 'bg_running', 'bg_ask',
    'badge_idle', 'badge_running', 'badge_ask', 'badge_offline',
    'dot_idle', 'dot_running', 'dot_ask', 'dot_offline',
    'add_btn_bg', 'icon_btn_bg', 'chip_bg', 'danger_bg', 'tool_pill_bg', 'running_bar',
    'opt_bg', 'opt_rec_bg', 'row_ask_bg', 'row_run_bg', 'row_recent_bg',
    'ic_add', 'ic_refresh', 'quick_card_bg', 'handle_bg', 'input_bg', 'send_bg', 'target_bg',
]
COLOR_FIELDS = [
    'ink', 'ink_muted', 'ink_faint', 'accent', 'accent_ink',
    'status_ask', 'status_running', 'status_idle', 'status_offline', 'tool_ink', 'danger',
]


def camel(s: str) -> str:
    parts = s.split('_')
    return parts[0] + ''.join(x.title() for x in parts[1:])


def main():
    themes = build_themes()
    check_wcag(themes)

    day = ['<?xml version="1.0" encoding="utf-8"?>', '<resources>']
    night = ['<?xml version="1.0" encoding="utf-8"?>', '<resources>']
    for tid, modes in themes.items():
        for m in ('d', 'l'):
            for k, v in modes[m].items():
                day.append(f'    <color name="wt_{tid}_{m}_{k}">{v}</color>')
        for k, v in modes['l'].items():
            day.append(f'    <color name="wt_{tid}_s_{k}">{v}</color>')
        for k, v in modes['d'].items():
            night.append(f'    <color name="wt_{tid}_s_{k}">{v}</color>')
    day.append('</resources>\n')
    night.append('</resources>\n')
    with open(os.path.join(RES, 'values', 'widget_themes_colors.xml'), 'w') as fp:
        fp.write('\n'.join(day))
    with open(os.path.join(RES, 'values-night', 'widget_themes_colors.xml'), 'w') as fp:
        fp.write('\n'.join(night))

    draw_dir = os.path.join(RES, 'drawable')
    for f in os.listdir(draw_dir):
        if f.startswith('wt_') and f.endswith('.xml'):
            os.remove(os.path.join(draw_dir, f))
    count = 0
    for tid in themes:
        for m in ('d', 'l', 's'):
            for name, body in drawables_for(f'wt_{tid}_{m}').items():
                with open(os.path.join(draw_dir, f'wt_{tid}_{m}_{name}.xml'), 'w') as fp:
                    fp.write(body)
                count += 1
    print(f'wrote {count} drawables')

    with open(KT) as fp:
        kt = fp.read()
    marker = '    val defaultPack: WidgetThemePack'
    tail = kt[kt.index(marker):]
    packs = []
    for tid in themes:
        for m in ('d', 'l', 's'):
            p = f'wt_{tid}_{m}'
            body = '\n'.join(
                [f'        {camel(f)} = R.drawable.{p}_{f},' for f in DRAW_FIELDS]
                + [f'        {camel(f)} = R.color.{p}_{f},' for f in COLOR_FIELDS]
            )
            packs.append(f'    private val {tid.upper()}_{m.upper()} = WidgetThemePack(\n{body}\n    )')
    fields = '\n'.join(f'    val {camel(f)}: Int,' for f in DRAW_FIELDS + COLOR_FIELDS)
    new_kt = (
        'package dev.sean.pibuddy_app\n\n'
        'import android.content.Context\n'
        'import android.os.Build\n'
        'import android.widget.RemoteViews\n\n'
        '/**\n'
        ' * 桌面小组件与原生浮层(QuickAsk / QuickPrompt)多主题资源表。\n'
        ' * 四套配色(deep_space / graphite / celadon / atelier)× 三种明暗模式(dark / light / system):\n'
        ' * - dark / light 指向固定色值资源,不受系统深浅切换影响;\n'
        ' * - system 指向 values/ 与 values-night/ 配对资源,桌面切换系统深浅时自动重解色。\n'
        ' * 色板与 wt_* drawables 由 app/android/scripts/gen_widget_themes.py 生成,改色请改脚本后重跑。\n'
        ' */\n'
        f'data class WidgetThemePack(\n{fields}\n)\n\n'
        'object WidgetTheme {\n'
        + '\n\n'.join(packs)
        + '\n\n'
        + tail
    )
    with open(KT, 'w') as fp:
        fp.write(new_kt)
    print('updated WidgetTheme.kt')


if __name__ == '__main__':
    main()
