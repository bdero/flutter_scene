import 'harfbuzz.dart';

/// Returns the script shaper selected by script, direction and GSUB system.
String categorizeComplex(
  String? script,
  ShapingDirection direction,
  String gsubScript,
) {
  final fallback = gsubScript == 'DFLT' || gsubScript == 'latn';
  switch (script) {
    case 'Arab':
    case 'Syrc':
      return direction.isHorizontal &&
              (gsubScript != 'DFLT' || script == 'Arab')
          ? 'arabic'
          : 'default';
    case 'Thai':
    case 'Laoo':
      return 'thai';
    case 'Hang':
      return 'hangul';
    case 'Hebr':
      return 'hebrew';
    case 'Beng':
    case 'Deva':
    case 'Gujr':
    case 'Guru':
    case 'Knda':
    case 'Mlym':
    case 'Orya':
    case 'Taml':
    case 'Telu':
      return fallback
          ? 'default'
          : gsubScript.endsWith('3')
          ? 'use'
          : 'indic';
    case 'Khmr':
      return 'khmer';
    case 'Mymr':
      return fallback || gsubScript == 'mymr' ? 'default' : 'myanmar';
    case 'Qaag':
      return 'myanmar_zawgyi';
    default:
      return !fallback && _useScripts.contains(script) ? 'use' : 'default';
  }
}

const _useScripts = <String>{
  'Tibt',
  'Mong',
  'Sinh',
  'Buhd',
  'Hano',
  'Tglg',
  'Tagb',
  'Limb',
  'Tale',
  'Bugi',
  'Khar',
  'Sylo',
  'Tfng',
  'Bali',
  'Nkoo',
  'Phag',
  'Cham',
  'Kali',
  'Lepc',
  'Rjng',
  'Saur',
  'Sund',
  'Egyp',
  'Java',
  'Kthi',
  'Mtei',
  'Lana',
  'Tavt',
  'Batk',
  'Brah',
  'Mand',
  'Cakm',
  'Plrd',
  'Shrd',
  'Takr',
  'Dupl',
  'Gran',
  'Khoj',
  'Sind',
  'Mahj',
  'Mani',
  'Modi',
  'Hmng',
  'Phlp',
  'Sidd',
  'Tirh',
  'Ahom',
  'Mult',
  'Adlm',
  'Bhks',
  'Marc',
  'Newa',
  'Gonm',
  'Soyo',
  'Zanb',
  'Dogr',
  'Gong',
  'Rohg',
  'Maka',
  'Medf',
  'Sogo',
  'Sogd',
  'Elym',
  'Nand',
  'Hmnp',
  'Wcho',
  'Chrs',
  'Diak',
  'Kits',
  'Yezi',
  'Cpmn',
  'Ougr',
  'Tnsa',
  'Toto',
  'Vith',
  'Kawi',
  'Nagm',
  'Gara',
  'Gukh',
  'Krai',
  'Onao',
  'Sunu',
  'Todr',
  'Tutg',
  'Berf',
  'Sidt',
  'Tayo',
  'Tols',
  'Jurc',
  'Pcun',
  'Seal',
};
