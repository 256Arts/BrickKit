#!/usr/bin/env python3
"""Regenerate the offline import table from https://rebrickable.com/downloads/.

Run python3 Scripts/generate-rebrickable-mapping.py to refresh, or supply a folder
containing the same six official .csv.gz downloads to reproduce a snapshot.
No account or API key is needed. Only IDs, not the catalogs, ship in the app.
"""

import argparse
import csv
import gzip
import hashlib
import io
import json
import lzma
import re
from collections import defaultdict
from pathlib import Path
from urllib.request import urlopen


RESOURCE = Path(__file__).resolve().parents[1] / 'Sources/BrickInventoryTools/RebrickableMapping.json.xz'


def unique(candidates):
    return {k: next(iter(v)) for k, v in candidates.items() if len(v) == 1}


def catalog_ids(rows, key, ids=None):
    # Match BrickCatalogBuilder's primary BL IDs. Non-export aliases do not
    # disambiguate a missing or conflicting export. Only known RB items with
    # *no* BL mapping at all retain the RB ID, as in the published catalog.
    exports = defaultdict(set)
    for row in rows:
        if row['ext_system'] == 'BL':
            candidates = exports[row[key]]
            if key == 'set_num' or row['is_export_id'] == 'True':
                candidates.add(row['ext_id'])
    if ids is None:
        # A color can never fall back to its RB number (RB 0 = black, BL 0 = N/A).
        return {k: int(v) for k, v in unique(exports).items() if v.isdecimal()}
    resolved = {i: i for i in ids if i not in exports}
    for source, target in unique(exports).items():
        if source in ids and re.fullmatch(r'[A-Za-z0-9._-]+', target):
            resolved[source] = target
    return resolved


def generate(folder):
    hashes = {}

    def table(name):
        filename = f'{name}.csv.gz'
        if folder:
            data = (folder / filename).read_bytes()
        else:
            with urlopen(f'https://cdn.rebrickable.com/media/downloads/{filename}', timeout=60) as response:
                data = response.read()
        csv_data = gzip.decompress(data)
        hashes[filename] = hashlib.sha256(csv_data).hexdigest()
        return csv.DictReader(io.StringIO(csv_data.decode('utf-8-sig'), newline=''))

    parts = {r['part_num'] for r in table('parts')}
    sets = {r['set_num'] for r in table('sets')}
    figs = {r['fig_num'] for r in table('minifigs')}
    part_rows = list(table('part_mappings'))
    set_rows = list(table('set_mappings'))
    color_rows = list(table('color_mappings'))
    part_ids = catalog_ids(part_rows, 'part_num', parts)
    set_ids = catalog_ids(set_rows, 'set_num', sets)
    fig_ids = catalog_ids(set_rows, 'set_num', figs)
    colors = catalog_ids(color_rows, 'id')

    # A source ID must identify just one RB item before translation, even
    # across item types. Some BO part IDs are specific to a BO color.
    owl, owl_colors, brickset = defaultdict(set), defaultdict(set), defaultdict(set)
    compound = set()
    # An exact Brickset lookup is unsafe where variants differ between systems;
    # require an explicit BS match there, including on either end of a rename.
    blocked = {i for i in sets if set_ids.get(i) != i}
    blocked.update(target for source, target in set_ids.items() if source != target)
    for row in part_rows:
        external = row['ext_id']
        if row['ext_system'] == 'BO' and re.fullmatch(r'[0-9]+(-[0-9]+)?', external):
            if '-' in external:
                compound.add(external)
            if row['is_import_id'] == 'True':
                owl[external].add(('P', row['part_num']))
    for row in color_rows:
        if row['ext_system'] == 'BO' and row['is_import_id'] == 'True':
            owl_colors[row['ext_id']].add(row['id'])
    for row in set_rows:
        source, external = row['set_num'], row['ext_id']
        if row['ext_system'] == 'BO' and external.isdecimal():
            owl[external].add(('M' if source in figs else 'S', source))
        if row['ext_system'] == 'BS' and source in sets:
            brickset[external].add(source)
            blocked.update((source, external))
    targets = {'P': part_ids, 'S': set_ids, 'M': fig_ids}
    owl_ids = {k: kind + targets[kind][v] for k, (kind, v) in unique(owl).items() if v in targets[kind]}
    # A known but unresolvable color-specific design must not fall back to
    # the generic BOID. An empty value is distinct from an absent key.
    for key in compound:
        owl_ids.setdefault(key, '')
    brickset_ids = {k: set_ids[v] for k, v in unique(brickset).items() if v in set_ids}
    result = {
        'attribution': 'Catalog data sourced from Rebrickable (https://rebrickable.com/downloads/).',
        'csvSHA256': hashes,
        'parts': part_ids, 'sets': set_ids, 'minifigs': fig_ids, 'colors': colors,
        'brickset': brickset_ids, 'blockedBrickset': sorted(blocked - brickset_ids.keys()),
        'brickOwl': owl_ids,
        'brickOwlColors': {k: colors[v] for k, v in unique(owl_colors).items() if v in colors},
    }
    for key, values in result.items():
        if not values:
            raise ValueError(f'Empty {key}; check the download schema')
        if key != 'attribution':
            print(f'{key}: {len(values)}')
    return lzma.compress(json.dumps(result, sort_keys=True, separators=(',', ':')).encode())


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', nargs='?', type=Path)
    parser.add_argument('--output', type=Path, default=RESOURCE)
    args = parser.parse_args()
    args.output.write_bytes(generate(args.folder))
