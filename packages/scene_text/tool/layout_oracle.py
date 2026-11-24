"""Print canonical layout records using fontTools and raw post glyph names.

Run with a font path and an optional collection face index.
"""
import json
import struct
import sys

from fontTools.cffLib import cffISOAdobeStrings, cffIExpertStrings, cffExpertSubsetStrings
from fontTools.ttLib import TTFont
from fontTools.ttLib.tables import otTables, otConverters
from fontTools.ttLib.tables.otBase import OTTableReader, FormatSwitchingBaseTable
from fontTools.ttLib.standardGlyphOrder import standardGlyphOrder


# Preserve fields that the editable model normally folds into dictionaries.
def preserve(cls):
    def read(self, raw, font):
        self.layout_format = self.Format
        self.layout_raw = raw
    cls.postRead = read


for _class in (otTables.SingleSubst, otTables.MultipleSubst,
               otTables.AlternateSubst, otTables.LigatureSubst):
    preserve(_class)


# Follow offset boundaries even when one child cannot be decoded.
_table_read = otConverters.Table.read
_array_read = otConverters.BaseConverter.readArray
_reader_array = OTTableReader.readArray
_lookup_converter = otConverters.SubTable.getConverter
_format_read = FormatSwitchingBaseTable.readFormat


def validate_definition(data, at, coverage):
    fmt = struct.unpack_from('>H', data, at)[0]
    minimum = 6 if not coverage and fmt == 1 else 4
    if fmt not in (1, 2) or at + minimum > len(data):
        raise ValueError('invalid required layout definition')
    if fmt == 1 and coverage:
        count = min(struct.unpack_from('>H', data, at + 2)[0],
                    (len(data) - at - 4) // 2)
        glyphs = struct.unpack_from('>' + 'H' * count, data, at + 4)
        if any(a >= b for a, b in zip(glyphs, glyphs[1:])):
            raise ValueError('coverage glyphs are not strictly increasing')
    elif fmt == 2:
        count = min(struct.unpack_from('>H', data, at + 2)[0],
                    (len(data) - at - 4) // 6)
        previous = -1
        for i in range(count):
            first, last = struct.unpack_from('>HH', data, at + 4 + i * 6)
            if first > last:
                continue
            if first <= previous:
                raise ValueError('layout ranges overlap or are unsorted')
            previous = last


def format_read(self, reader):
    _format_read(self, reader)
    if type(self).__name__ in ('Coverage', 'ClassDef'):
        validate_definition(reader.data, reader.offset, type(self).__name__ == 'Coverage')
    maximum = {'Coverage': 2, 'ClassDef': 2, 'SingleSubst': 2,
               'MultipleSubst': 1, 'AlternateSubst': 1, 'LigatureSubst': 1,
               'ReverseChainSingleSubst': 1, 'ContextSubst': 3,
               'ChainContextSubst': 3, 'ContextPos': 3, 'ChainContextPos': 3,
               'SinglePos': 2, 'PairPos': 2, 'CursivePos': 1,
               'MarkBasePos': 1, 'MarkLigPos': 1, 'MarkMarkPos': 1,
               'ExtensionSubst': 1, 'ExtensionPos': 1}.get(type(self).__name__)
    if self.Format not in self.converters or (maximum and self.Format > maximum):
        raise ValueError('unsupported table format ' + str(self.Format))
    if self.Format in (1, 2) and type(self).__name__ in (
            'ContextSubst', 'ContextPos', 'ChainContextSubst', 'ChainContextPos'):
        # Only the coverage is required. An absent or malformed class
        # definition reads as None (every glyph in class 0), as HarfBuzz
        # neuters it.
        offset = struct.unpack_from('>H', reader.data, reader.offset + 2)[0]
        if offset == 0:
            raise ValueError('missing required context coverage')
        validate_definition(reader.data, reader.offset + offset, True)


def table_read(self, reader, font, table_dict):
    offset = self.readOffset(reader)
    if offset == 0:
        return None
    state = tuple(sorted((k, v if isinstance(v, (int, float, str, type(None))) else id(v))
                         for k, v in (reader.localState or {}).items()))
    key = (reader.tableTag, reader.offset + offset, self.tableClass, state)
    cache = font.__dict__.setdefault('_layout_offset_cache', {})
    if key in cache:
        return cache[key]
    cache[key] = None
    try:
        table = self.tableClass()
        table.decompile(reader.getSubReader(offset), font)
        cache[key] = table
        return table
    except (struct.error, IndexError, KeyError, ValueError, AssertionError):
        return None


def array_read(self, reader, font, table_dict, count):
    size = self.getRecordSize(reader)
    if isinstance(size, int) and size > 0:
        count = min(count, max(0, (len(reader.data) - reader.pos) // size))
    return _array_read(self, reader, font, table_dict, count)


def reader_array(self, typecode, staticSize, count):
    count = min(count, max(0, (len(self.data) - self.pos) // staticSize))
    return _reader_array(self, typecode, staticSize, count)


class UnknownOffset(otConverters.Table):
    def getRecordSize(self, reader):
        return 2

    def read(self, reader, font, table_dict):
        self.readOffset(reader)
        return None


def lookup_converter(self, table_type, lookup_type):
    try:
        return _lookup_converter(self, table_type, lookup_type)
    except KeyError:
        return UnknownOffset(self.name, self.repeat, self.aux, None)



def lookup_decompile(self, reader, font):
    self.LookupType, self.LookupFlag, count = struct.unpack_from(
        '>HHH', reader.data, reader.offset)
    reader.pos = reader.offset + 6
    cls = otTables.lookupTypes[reader.tableTag].get(self.LookupType)
    size = min(count, max(0, (len(reader.data) - reader.pos) // 2))
    converter = (otConverters.Table('SubTable', None, None, cls) if cls else
                 UnknownOffset('SubTable', None, None, None))
    self.SubTable = [converter.read(reader, font, {}) for _ in range(size)]
    self.SubTableCount = size
    if self.LookupFlag & 16:
        at = reader.offset + 6 + count * 2
        self.MarkFilteringSet = (struct.unpack_from('>H', reader.data, at)[0]
                                 if at + 2 <= len(reader.data) else None)


otTables.Lookup.decompile = lookup_decompile

FormatSwitchingBaseTable.readFormat = format_read
otConverters.Table.read = table_read
otConverters.BaseConverter.readArray = array_read
OTTableReader.readArray = reader_array
otConverters.SubTable.getConverter = lookup_converter

_feature_decompile = otTables.Feature.decompile


def feature_decompile(self, reader, font):
    self.layout_params_offset = struct.unpack_from('>H', reader.data, reader.offset)[0]
    _feature_decompile(self, reader, font)


otTables.Feature.decompile = feature_decompile


def emit(label, data):
    print(label + ' ' + json.dumps(data, ensure_ascii=False, sort_keys=True,
                                  separators=(',', ':')))


def number(value):
    return int(value) if int(value) == value else value


class LayoutDump:
    def __init__(self, font):
        self.font = font
        self.gid = font.getGlyphID

    def coverage(self, table):
        return None if table is None else [self.gid(g) for g in table.glyphs]

    def classes(self, table):
        return None if table is None else sorted(
            [self.gid(g), c] for g, c in table.classDefs.items() if c)

    def device(self, table):
        if table is None:
            return None
        if table.DeltaFormat == 0x8000:
            return dict(format=table.DeltaFormat, outer=table.StartSize, inner=table.EndSize)
        return dict(format=table.DeltaFormat, start=table.StartSize,
                    end=table.EndSize, deltas=table.DeltaValue)

    def anchor(self, table):
        if table is None:
            return None
        result = dict(format=table.Format, x=table.XCoordinate, y=table.YCoordinate)
        if table.Format == 2:
            result['point'] = table.AnchorPoint
        if table.Format == 3:
            result['xDevice'] = self.device(table.XDeviceTable)
            result['yDevice'] = self.device(table.YDeviceTable)
        return result

    def value(self, table, fmt):
        result = dict(format=fmt)
        for bit, field, key in ((1, 'XPlacement', 'xPlacement'),
                                (2, 'YPlacement', 'yPlacement'),
                                (4, 'XAdvance', 'xAdvance'), (8, 'YAdvance', 'yAdvance'),
                                (16, 'XPlaDevice', 'xPlacementDevice'),
                                (32, 'YPlaDevice', 'yPlacementDevice'),
                                (64, 'XAdvDevice', 'xAdvanceDevice'),
                                (128, 'YAdvDevice', 'yAdvanceDevice')):
            if fmt & bit:
                v = getattr(table, field, None if bit >= 16 else 0)
                result[key] = self.device(v) if bit >= 16 else v
        return result

    def lang(self, table):
        return None if table is None else dict(required=table.ReqFeatureIndex,
                                               features=table.FeatureIndex)

    def feature(self, table):
        return None if table is None else dict(paramsOffset=table.layout_params_offset,
                                               lookups=table.LookupListIndex)

    def condition(self, table):
        if table is None:
            return None
        result = dict(format=table.Format)
        if table.Format == 1:
            result.update(axis=table.AxisIndex, min=number(table.FilterRangeMinValue),
                          max=number(table.FilterRangeMaxValue))
        elif table.Format == 2:
            result.update(value=table.DefaultValue, variationIndex=table.VarIdx)
        elif table.Format in (3, 4):
            result['conditions'] = [self.condition(t) for t in table.ConditionTable]
        elif table.Format == 5:
            result['condition'] = self.condition(table.ConditionTable)
        return result

    def variations(self, table):
        if table is None:
            return None
        return [dict(conditions=None if rec.ConditionSet is None else [
                        self.condition(c) for c in rec.ConditionSet.ConditionTable],
                     substitutions=None if rec.FeatureTableSubstitution is None else [
                         dict(index=r.FeatureIndex, feature=self.feature(r.Feature))
                         for r in rec.FeatureTableSubstitution.SubstitutionRecord])
                for rec in table.FeatureVariationRecord]

    def header(self, table):
        return dict(version=table.Version,
            scripts=None if table.ScriptList is None else [
                dict(tag=r.ScriptTag, default=self.lang(r.Script.DefaultLangSys),
                     languages=[dict(tag=l.LangSysTag, lang=self.lang(l.LangSys))
                                for l in r.Script.LangSysRecord])
                for r in table.ScriptList.ScriptRecord],
            features=None if table.FeatureList is None else [
                dict(tag=r.FeatureTag, feature=self.feature(r.Feature))
                for r in table.FeatureList.FeatureRecord],
            variations=self.variations(getattr(table, 'FeatureVariations', None)),
            lookupCount=0 if table.LookupList is None else len(table.LookupList.Lookup))

    def records(self, table, pos):
        return [[r.SequenceIndex, r.LookupListIndex] for r in
                getattr(table, 'PosLookupRecord' if pos else 'SubstLookupRecord')]

    def context(self, table, pos, chained):
        result = dict(format=table.Format)
        prefix = 'Pos' if pos else 'Sub'
        if table.Format == 3:
            if chained:
                result.update(backtrack=[self.coverage(c) for c in table.BacktrackCoverage],
                              input=[self.coverage(c) for c in table.InputCoverage],
                              lookahead=[self.coverage(c) for c in table.LookAheadCoverage])
            else:
                result['input'] = [self.coverage(c) for c in table.Coverage]
            result['records'] = self.records(table, pos)
            return result
        result['coverage'] = self.coverage(table.Coverage)
        if table.Format == 2:
            if chained:
                result.update(backtrackClass=self.classes(table.BacktrackClassDef),
                              inputClass=self.classes(table.InputClassDef),
                              lookaheadClass=self.classes(table.LookAheadClassDef))
            else:
                result['classDef'] = self.classes(table.ClassDef)
        stem = ('Chain' if chained else '') + prefix
        set_name = stem + ('RuleSet' if table.Format == 1 else 'ClassSet')
        rule_name = stem + ('Rule' if table.Format == 1 else 'ClassRule')
        result['sets'] = []
        for rule_set in getattr(table, set_name):
            if rule_set is None:
                result['sets'].append(None)
                continue
            rules = []
            for rule in getattr(rule_set, rule_name):
                if rule is None:
                    rules.append(None)
                    continue
                convert = self.gid if table.Format == 1 else int
                inp = rule.Input if chained or table.Format == 1 else rule.Class
                record = dict(input=[convert(g) for g in inp], records=self.records(rule, pos))
                # A rule with no input matches but never runs its lookups.
                if getattr(rule, 'InputGlyphCount' if chained else 'GlyphCount', 1) == 0:
                    record['records'] = []
                if chained:
                    record.update(backtrack=[convert(g) for g in rule.Backtrack],
                                  lookahead=[convert(g) for g in rule.LookAhead])
                rules.append(record)
            result['sets'].append(rules)
        return result

    def substitution(self, table, kind):
        if kind in (5, 6):
            return self.context(table, False, kind == 6)
        if kind == 8:
            return dict(format=table.Format, coverage=self.coverage(table.Coverage),
                        backtrack=[self.coverage(c) for c in table.BacktrackCoverage],
                        lookahead=[self.coverage(c) for c in table.LookAheadCoverage],
                        substitutes=[self.gid(g) for g in table.Substitute])
        raw = table.layout_raw
        result = dict(format=table.layout_format, coverage=self.coverage(raw['Coverage']))
        if kind == 1:
            if table.layout_format == 1:
                result['delta'] = (raw['DeltaGlyphID'] + 32768) % 65536 - 32768
            else:
                result['substitutes'] = [self.gid(g) for g in raw['Substitute']]
        elif kind == 2:
            result['sequences'] = [None if s is None else [self.gid(g) for g in s.Substitute] for s in raw['Sequence']]
        elif kind == 3:
            result['alternates'] = [None if s is None else [self.gid(g) for g in s.Alternate] for s in raw['AlternateSet']]
        elif kind == 4:
            result['ligatures'] = [None if s is None else [None if l is None else dict(glyph=self.gid(l.LigGlyph),
                                        components=[self.gid(g) for g in l.Component])
                                   for l in s.Ligature] for s in raw['LigatureSet']]
        return result

    def marks(self, table):
        return [dict(markClass=r.Class, anchor=self.anchor(r.MarkAnchor)) for r in table.MarkRecord]

    def positioning(self, table, kind):
        if kind in (7, 8):
            return self.context(table, True, kind == 8)
        result = dict(format=table.Format)
        if kind in (1, 2, 3):
            result['coverage'] = self.coverage(table.Coverage)
        if kind == 1:
            result.update(valueFormat=table.ValueFormat,
                          values=[self.value(v, table.ValueFormat) for v in
                                  ([table.Value] if table.Format == 1 else table.Value)])
        elif kind == 2:
            a, b = table.ValueFormat1, table.ValueFormat2
            result.update(valueFormat1=a, valueFormat2=b)
            if table.Format == 1:
                result['sets'] = [[dict(second=p.SecondGlyph and self.gid(p.SecondGlyph),
                                      value1=self.value(p.Value1, a), value2=self.value(p.Value2, b))
                                   for p in s.PairValueRecord] for s in table.PairSet]
            else:
                result.update(classDef1=self.classes(table.ClassDef1),
                              classDef2=self.classes(table.ClassDef2),
                              class1Count=table.Class1Count, class2Count=table.Class2Count,
                              rows=[[dict(value1=self.value(p.Value1, a), value2=self.value(p.Value2, b))
                                     for p in r.Class2Record] for r in table.Class1Record])
        elif kind == 3:
            result['entries'] = [[self.anchor(r.EntryAnchor), self.anchor(r.ExitAnchor)]
                                 for r in table.EntryExitRecord]
        elif kind in (4, 5, 6):
            result['classCount'] = table.ClassCount
            if kind == 4:
                result.update(markCoverage=self.coverage(table.MarkCoverage),
                              baseCoverage=self.coverage(table.BaseCoverage), marks=self.marks(table.MarkArray),
                              anchors=[[self.anchor(a) for a in r.BaseAnchor] for r in table.BaseArray.BaseRecord])
            elif kind == 5:
                result.update(markCoverage=self.coverage(table.MarkCoverage),
                              ligatureCoverage=self.coverage(table.LigatureCoverage), marks=self.marks(table.MarkArray),
                              anchors=[None if l is None else [[self.anchor(a) for a in r.LigatureAnchor]
                                       for r in l.ComponentRecord] for l in table.LigatureArray.LigatureAttach])
            else:
                result.update(mark1Coverage=self.coverage(table.Mark1Coverage),
                              mark2Coverage=self.coverage(table.Mark2Coverage), marks=self.marks(table.Mark1Array),
                              anchors=[[self.anchor(a) for a in r.Mark2Anchor] for r in table.Mark2Array.Mark2Record])
        return result

    def layout(self, tag):
        if tag not in self.font:
            emit(tag, None)
            return
        table = self.font[tag].table
        emit(tag, self.header(table))
        if table.LookupList is None:
            return
        for i, lookup in enumerate(table.LookupList.Lookup):
            if lookup is None:
                emit(f'{tag}.lookup[{i}]', None)
                continue
            kind = lookup.LookupType
            extended = kind == (7 if tag == 'GSUB' else 9)
            if extended and lookup.SubTable and lookup.SubTable[0] is not None:
                kind = lookup.SubTable[0].ExtensionLookupType
            emit(f'{tag}.lookup[{i}]', dict(type=kind, flag=lookup.LookupFlag,
                 markFilteringSet=getattr(lookup, 'MarkFilteringSet', None), count=len(lookup.SubTable)))
            for j, subtable in enumerate(lookup.SubTable):
                if subtable is None:
                    emit(f'{tag}.lookup[{i}].subtable[{j}]', None)
                    continue
                if extended:
                    if subtable.ExtensionLookupType != kind:
                        emit(f'{tag}.lookup[{i}].subtable[{j}]', None)
                        continue
                    subtable = subtable.ExtSubTable
                    if subtable is None:
                        emit(f'{tag}.lookup[{i}].subtable[{j}]', None)
                        continue
                emit(f'{tag}.lookup[{i}].subtable[{j}]',
                     self.substitution(subtable, kind) if tag == 'GSUB' else self.positioning(subtable, kind))

    def gdef(self):
        if 'GDEF' not in self.font:
            emit('GDEF', None)
            return
        t = self.font['GDEF'].table
        store = getattr(t, 'VarStore', None)
        regions = None if store is None else dict(
            format=store.Format, axisCount=store.VarRegionList.RegionAxisCount,
            regions=[[[number(a.StartCoord), number(a.PeakCoord), number(a.EndCoord)]
                      for a in r.VarRegionAxis] for r in store.VarRegionList.Region],
            items=[dict(wordCount=d.NumShorts, regionIndexes=d.VarRegionIndex, deltas=d.Item)
                   for d in store.VarData])
        sets = getattr(t, 'MarkGlyphSetsDef', None)
        emit('GDEF', dict(version=t.Version, glyphClasses=self.classes(t.GlyphClassDef),
                         markAttachClasses=self.classes(t.MarkAttachClassDef),
                         markSets=None if sets is None else [self.coverage(c) for c in sets.Coverage], store=regions))

    def kern(self):
        if 'kern' not in self.font:
            emit('kern', None)
            return
        data = self.font.reader['kern']
        major = struct.unpack_from('>H', data)[0]
        apple = major == 1
        count = struct.unpack_from('>I' if apple else '>H', data, 4 if apple else 2)[0]
        offset = 8 if apple else 4
        header_size = 8 if apple else 6
        headers = []
        for _ in range(min(count, (len(data) - offset) // header_size)):
            if offset + header_size > len(data):
                break
            length = struct.unpack_from('>I' if apple else '>H', data,
                                        offset if apple else offset + 2)[0]
            if length < header_size:
                break
            length = min(length, len(data) - offset)
            fmt = data[offset + (5 if apple else 4)]
            coverage = data[offset + (4 if apple else 5)]
            headers.append(dict(format=fmt, coverage=coverage, apple=apple,
                tupleIndex=struct.unpack_from('>H', data, offset + 6)[0] if apple else None,
                horizontal=(not bool(coverage & 128)) if apple else bool(coverage & 1),
                minimum=not apple and bool(coverage & 2),
                crossStream=bool(coverage & (64 if apple else 4)),
                override=not apple and bool(coverage & 8), variation=apple and bool(coverage & 32)))
            offset += length
        emit('kern', dict(version=65536 if apple else 0, count=len(headers)))
        tables = self.font['kern'].kernTables
        for i, header in enumerate(headers):
            if header['format'] == 0:
                header['pairs'] = sorted([self.gid(a), self.gid(b), v]
                    for (a, b), v in tables[i].kernTable.items())
            emit(f'kern.subtable[{i}]', header)


def raw_names(font):
    count = font['maxp'].numGlyphs if 'maxp' in font else len(font.getGlyphOrder())
    names = [None] * count
    if 'post' in font:
        data = font.reader['post']
        version = struct.unpack_from('>I', data)[0]
        if version == 0x10000:
            names[:min(count, 258)] = standardGlyphOrder[:min(count, 258)]
        elif version == 0x20000:
            declared = struct.unpack_from('>H', data, 32)[0]
            n = min(declared, (len(data) - 34) // 2)
            ids = struct.unpack_from('>' + 'H' * n, data, 34)
            offset = 34 + declared * 2
            custom = []
            for _ in range(max(ids, default=257) - 257):
                if offset >= len(data):
                    break
                size = data[offset]
                offset += 1
                if offset + size > len(data):
                    break
                custom.append(data[offset:offset + size].decode('latin1'))
                offset += size
            for g, index in enumerate(ids[:count]):
                names[g] = standardGlyphOrder[index] if index < 258 else (
                    custom[index - 258] if index - 258 < len(custom) else None)
    cff_names = [None] * count
    if 'CFF ' in font:
        top = font['CFF '].cff.topDictIndex[0]
        if not hasattr(top, 'ROS'):
            charset_offset = top.rawDict.get('charset', 0)
            if charset_offset <= 2:
                charset = (cffISOAdobeStrings, cffIExpertStrings,
                           cffExpertSubsetStrings)[charset_offset]
            else:
                data = font.reader['CFF ']
                fmt = data[charset_offset]
                offset = charset_offset + 1
                sids = [0]
                while len(sids) < count:
                    first = struct.unpack_from('>H', data, offset)[0]
                    offset += 2
                    if fmt == 0:
                        size = 1
                    elif fmt == 1:
                        size = data[offset] + 1
                        offset += 1
                    elif fmt == 2:
                        size = struct.unpack_from('>H', data, offset)[0] + 1
                        offset += 2
                    else:
                        raise ValueError('unsupported CFF charset format ' + str(fmt))
                    sids.extend(range(first, first + size))
                charset = [top.strings[sid] for sid in sids]
            for i, name in enumerate(charset[:count]):
                cff_names[i] = name
    for i in range(count):
        emit(f'name[{i}]', dict(post=names[i], cff=cff_names[i]))


def uvs(font):
    if 'cmap' not in font:
        return
    for table in font['cmap'].tables:
        if table.format == 14:
            for selector, mappings in sorted(table.uvsDict.items()):
                emit(f'uvs[{selector}]', [[code, None if name is None else font.getGlyphID(name)]
                                        for code, name in sorted(mappings)])
            return


def main():
    font = TTFont(sys.argv[1], fontNumber=int(sys.argv[2]) if len(sys.argv) > 2 else 0,
                  lazy=False)
    dump = LayoutDump(font)
    dump.gdef()
    dump.layout('GSUB')
    dump.layout('GPOS')
    dump.kern()
    raw_names(font)
    uvs(font)


if __name__ == '__main__':
    main()
