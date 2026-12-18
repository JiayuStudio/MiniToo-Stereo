"""Recompute selected results published with the MiniToo experiments."""
from collections import Counter
import csv
from decimal import Decimal
from pathlib import Path


def table(name):
    with (Path(__file__).resolve().parents[1] / 'data' / (name + '.csv')).open(
        encoding='utf-8', newline=''
    ) as handle:
        rows = list(csv.DictReader(handle))
    if not rows or any(None in row or None in row.values() for row in rows):
        raise ValueError('Empty or ragged CSV: ' + name)
    return rows


def check(actual, expected):
    if actual != expected:
        raise ValueError(f'Expected {expected!r}, got {actual!r}')


tables = {name: table(name) for name in (
    'listening', 'mac-controls', 'mac-acoustic', 'mac-calibration',
    'synthetic', 'neo-routes', 'neo-transfer', 'speaker-services'
)}
counts = [len(rows) for rows in tables.values()]
check(counts, [16, 56, 23, 19, 19, 1, 1, 1])
print(f'{len(tables)} tables, {sum(counts)} rows')

acoustic = tables['mac-acoustic']
check(Counter(r['status'] for r in acoustic), {'ok': 19, 'weak': 2, 'unstable': 2})
for row in acoustic:
    check(bool(row['delta_ms']), row['status'] == 'ok')
sweep = [Decimal(r['delta_ms']) for r in acoustic if r['series'] == 'sweep'
         and r['extra_l_frames'] == '248' and r['extra_r_frames'] == '0']
check(len(sweep), 3)
check(max(sweep) - min(sweep), Decimal('3.334'))
print('Mac acoustic measurements: 19 accepted, 4 rejected, fixed-delay range 3.334 ms')

recent = [r['residual_abs_ms'] for r in tables['mac-calibration']
          if r['version'] == '0.3.0' and r['residual_abs_ms']]
check(recent, ['0.89', '1.80', '0.74'])
print('Mac 0.3.0 initial retry, reconnect best, requested retest (ms):', *recent)

cases = [r for r in tables['synthetic'] if r['platform'] == 'mac']
errors = [abs(Decimal(r['estimated_ms']) - Decimal(r['injected_ms']))
          for r in cases if r['result'] == 'ok']
check((len(errors), len(cases) - len(errors), max(errors)), (8, 9, Decimal('0.0053')))
print('Mac synthetic signals only, largest absolute error (ms):', max(errors))

neo = tables['neo-routes'][0]
check([int(neo[k]) for k in ('sessions', 'mac_links', 'screen_acks', 'polls',
                            'same_output', 'independent_lr', 'playback_allowed', 'mic_used')],
      [1, 0, 2, 40, 40, 0, 0, 0])
print('Neo: 1 session, 40 polls, 0 independent stereo routes')

transfer = tables['neo-transfer'][0]
check([int(transfer[k]) for k in ('android_api', 'routes', 'selected', 'selectable', 'transferable',
                                  'a2dpAfter', 'selectableAfter')], [36, 3, 1, 0, 2, 1, 0])
check([int(transfer[k]) for k in ('samples', 'bothToNew', 'independent')], [100, 100, 0])
print('Neo transfer: 100 observations, both tracks moved together, 0 independent routes')

services = tables['speaker-services'][0]
check([int(services[k]) for k in ('speakers', 'gattServicesEach', 'ascs', 'bass', 'pacs', 'cas', 'csis',
                                   'serialRecordsEach', 'ae00Sdp', 'modeReplyPort1', 'modeReplyPort10')],
      [2, 2, 0, 0, 0, 0, 0, 2, 0, 2, 0])
print('Speakers: 2 checked, 2 mode replies on port 1, 0 on port 10')

rounds, replies, version, family = (int(services[k]) for k in (
    'versionRounds', 'versionReplies', 'reportedVersion', 'hardwareFamily'))
check([rounds, replies, version, family], [2, 4, 343011, 343])
check(replies, rounds * int(services['speakers']))
check(version // 1000, family)
print(f'MiniToo firmware: {replies} matching replies, version {version}, family {family}')
