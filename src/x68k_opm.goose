// YM2151 (OPM) FM sound synthesizer for X68000.
//
// Ported to Goose from ymfm (Aaron Giles, BSD-3-Clause) via ymfm-opm
// (x68k_native_runtime). Contains no FMGEN code or tables.
// See COPYING.ymfm and THIRD_PARTY_NOTICES.md for license terms.

namespace opm;

let ::OPM_VOLUME_DB = -16; // -8 dB default gain (0.5 dB steps)

// ---- Shared Yamaha FM hardware tables (ymfm, BSD-3-Clause) ----

// 4.8 logarithmic attenuation for 1/4 period of abs(sin(x)).
let SIN_TABLE: u16[256] = [
    0x859, 0x6C3, 0x607, 0x58B, 0x52E, 0x4E4, 0x4A6, 0x471, 0x443, 0x41A, 0x3F5, 0x3D3, 0x3B5,
    0x398, 0x37E, 0x365, 0x34E, 0x339, 0x324, 0x311, 0x2FF, 0x2ED, 0x2DC, 0x2CD, 0x2BD, 0x2AF,
    0x2A0, 0x293, 0x286, 0x279, 0x26D, 0x261, 0x256, 0x24B, 0x240, 0x236, 0x22C, 0x222, 0x218,
    0x20F, 0x206, 0x1FD, 0x1F5, 0x1EC, 0x1E4, 0x1DC, 0x1D4, 0x1CD, 0x1C5, 0x1BE, 0x1B7, 0x1B0,
    0x1A9, 0x1A2, 0x19B, 0x195, 0x18F, 0x188, 0x182, 0x17C, 0x177, 0x171, 0x16B, 0x166, 0x160,
    0x15B, 0x155, 0x150, 0x14B, 0x146, 0x141, 0x13C, 0x137, 0x133, 0x12E, 0x129, 0x125, 0x121,
    0x11C, 0x118, 0x114, 0x10F, 0x10B, 0x107, 0x103, 0x0FF, 0x0FB, 0x0F8, 0x0F4, 0x0F0, 0x0EC,
    0x0E9, 0x0E5, 0x0E2, 0x0DE, 0x0DB, 0x0D7, 0x0D4, 0x0D1, 0x0CD, 0x0CA, 0x0C7, 0x0C4, 0x0C1,
    0x0BE, 0x0BB, 0x0B8, 0x0B5, 0x0B2, 0x0AF, 0x0AC, 0x0A9, 0x0A7, 0x0A4, 0x0A1, 0x09F, 0x09C,
    0x099, 0x097, 0x094, 0x092, 0x08F, 0x08D, 0x08A, 0x088, 0x086, 0x083, 0x081, 0x07F, 0x07D,
    0x07A, 0x078, 0x076, 0x074, 0x072, 0x070, 0x06E, 0x06C, 0x06A, 0x068, 0x066, 0x064, 0x062,
    0x060, 0x05E, 0x05C, 0x05B, 0x059, 0x057, 0x055, 0x053, 0x052, 0x050, 0x04E, 0x04D, 0x04B,
    0x04A, 0x048, 0x046, 0x045, 0x043, 0x042, 0x040, 0x03F, 0x03E, 0x03C, 0x03B, 0x039, 0x038,
    0x037, 0x035, 0x034, 0x033, 0x031, 0x030, 0x02F, 0x02E, 0x02D, 0x02B, 0x02A, 0x029, 0x028,
    0x027, 0x026, 0x025, 0x024, 0x023, 0x022, 0x021, 0x020, 0x01F, 0x01E, 0x01D, 0x01C, 0x01B,
    0x01A, 0x019, 0x018, 0x017, 0x017, 0x016, 0x015, 0x014, 0x014, 0x013, 0x012, 0x011, 0x011,
    0x010, 0x00F, 0x00F, 0x00E, 0x00D, 0x00D, 0x00C, 0x00C, 0x00B, 0x00A, 0x00A, 0x009, 0x009,
    0x008, 0x008, 0x007, 0x007, 0x007, 0x006, 0x006, 0x005, 0x005, 0x005, 0x004, 0x004, 0x004,
    0x003, 0x003, 0x003, 0x002, 0x002, 0x002, 0x002, 0x001, 0x001, 0x001, 0x001, 0x001, 0x001,
    0x001, 0x000, 0x000, 0x000, 0x000, 0x000, 0x000, 0x000, 0x000,
];

// 10-bit mantissas (implied leading 1, shifted left by 2) for 2^(-x/256).
let POWER_TABLE: u16[256] = [
    0x1FE8, 0x1FD4, 0x1FBC, 0x1FA8, 0x1F90, 0x1F7C, 0x1F68, 0x1F50, 0x1F3C, 0x1F24, 0x1F10, 0x1EFC,
    0x1EE4, 0x1ED0, 0x1EB8, 0x1EA4, 0x1E90, 0x1E7C, 0x1E64, 0x1E50, 0x1E3C, 0x1E28, 0x1E10, 0x1DFC,
    0x1DE8, 0x1DD4, 0x1DC0, 0x1DA8, 0x1D94, 0x1D80, 0x1D6C, 0x1D58, 0x1D44, 0x1D30, 0x1D1C, 0x1D08,
    0x1CF4, 0x1CE0, 0x1CCC, 0x1CB8, 0x1CA4, 0x1C90, 0x1C7C, 0x1C68, 0x1C54, 0x1C40, 0x1C2C, 0x1C18,
    0x1C08, 0x1BF4, 0x1BE0, 0x1BCC, 0x1BB8, 0x1BA4, 0x1B94, 0x1B80, 0x1B6C, 0x1B58, 0x1B48, 0x1B34,
    0x1B20, 0x1B10, 0x1AFC, 0x1AE8, 0x1AD4, 0x1AC4, 0x1AB0, 0x1AA0, 0x1A8C, 0x1A78, 0x1A68, 0x1A54,
    0x1A44, 0x1A30, 0x1A20, 0x1A0C, 0x19FC, 0x19E8, 0x19D8, 0x19C4, 0x19B4, 0x19A0, 0x1990, 0x197C,
    0x196C, 0x195C, 0x1948, 0x1938, 0x1924, 0x1914, 0x1904, 0x18F0, 0x18E0, 0x18D0, 0x18C0, 0x18AC,
    0x189C, 0x188C, 0x1878, 0x1868, 0x1858, 0x1848, 0x1838, 0x1824, 0x1814, 0x1804, 0x17F4, 0x17E4,
    0x17D4, 0x17C0, 0x17B0, 0x17A0, 0x1790, 0x1780, 0x1770, 0x1760, 0x1750, 0x1740, 0x1730, 0x1720,
    0x1710, 0x1700, 0x16F0, 0x16E0, 0x16D0, 0x16C0, 0x16B0, 0x16A0, 0x1690, 0x1680, 0x1670, 0x1664,
    0x1654, 0x1644, 0x1634, 0x1624, 0x1614, 0x1604, 0x15F8, 0x15E8, 0x15D8, 0x15C8, 0x15BC, 0x15AC,
    0x159C, 0x158C, 0x1580, 0x1570, 0x1560, 0x1550, 0x1544, 0x1534, 0x1524, 0x1518, 0x1508, 0x14F8,
    0x14EC, 0x14DC, 0x14D0, 0x14C0, 0x14B0, 0x14A4, 0x1494, 0x1488, 0x1478, 0x146C, 0x145C, 0x1450,
    0x1440, 0x1430, 0x1424, 0x1418, 0x1408, 0x13FC, 0x13EC, 0x13E0, 0x13D0, 0x13C4, 0x13B4, 0x13A8,
    0x139C, 0x138C, 0x1380, 0x1370, 0x1364, 0x1358, 0x1348, 0x133C, 0x1330, 0x1320, 0x1314, 0x1308,
    0x12F8, 0x12EC, 0x12E0, 0x12D4, 0x12C4, 0x12B8, 0x12AC, 0x12A0, 0x1290, 0x1284, 0x1278, 0x126C,
    0x1260, 0x1250, 0x1244, 0x1238, 0x122C, 0x1220, 0x1214, 0x1208, 0x11F8, 0x11EC, 0x11E0, 0x11D4,
    0x11C8, 0x11BC, 0x11B0, 0x11A4, 0x1198, 0x118C, 0x1180, 0x1174, 0x1168, 0x115C, 0x1150, 0x1144,
    0x1138, 0x112C, 0x1120, 0x1114, 0x1108, 0x10FC, 0x10F0, 0x10E4, 0x10D8, 0x10CC, 0x10C0, 0x10B4,
    0x10A8, 0x10A0, 0x1094, 0x1088, 0x107C, 0x1070, 0x1064, 0x1058, 0x1050, 0x1044, 0x1038, 0x102C,
    0x1020, 0x1018, 0x100C, 0x1000,
];

// 6-bit ADSR rate -> 8 nibbles of 4-bit attenuation increments.
let ATTEN_INC_TABLE: u32[64] = [
    0x00000000, 0x00000000, 0x10101010, 0x10101010, 0x10101010, 0x10101010, 0x11101110, 0x11101110,
    0x10101010, 0x10111010, 0x11101110, 0x11111110, 0x10101010, 0x10111010, 0x11101110, 0x11111110,
    0x10101010, 0x10111010, 0x11101110, 0x11111110, 0x10101010, 0x10111010, 0x11101110, 0x11111110,
    0x10101010, 0x10111010, 0x11101110, 0x11111110, 0x10101010, 0x10111010, 0x11101110, 0x11111110,
    0x10101010, 0x10111010, 0x11101110, 0x11111110, 0x10101010, 0x10111010, 0x11101110, 0x11111110,
    0x10101010, 0x10111010, 0x11101110, 0x11111110, 0x10101010, 0x10111010, 0x11101110, 0x11111110,
    0x11111111, 0x21112111, 0x21212121, 0x22212221, 0x22222222, 0x42224222, 0x42424242, 0x44424442,
    0x44444444, 0x84448444, 0x84848484, 0x88848884, 0x88888888, 0x88888888, 0x88888888, 0x88888888,
];

// 32 keycodes * 4 detune magnitudes (index = keycode * 4 + (dt & 3)).
let DETUNE_TABLE: u8[128] = [
    0, 0, 1, 2,   0, 0, 1, 2,   0, 0, 1, 2,   0, 0, 1, 2,
    0, 1, 2, 2,   0, 1, 2, 3,   0, 1, 2, 3,   0, 1, 2, 3,
    0, 1, 2, 4,   0, 1, 3, 4,   0, 1, 3, 4,   0, 1, 3, 5,
    0, 2, 4, 5,   0, 2, 4, 6,   0, 2, 4, 6,   0, 2, 5, 7,
    0, 2, 5, 8,   0, 3, 6, 8,   0, 3, 6, 9,   0, 3, 7, 10,
    0, 4, 8, 11,  0, 4, 8, 12,  0, 4, 9, 13,  0, 5, 10, 14,
    0, 5, 11, 16, 0, 6, 12, 17, 0, 6, 13, 19, 0, 7, 14, 20,
    0, 8, 16, 22, 0, 8, 16, 22, 0, 8, 16, 22, 0, 8, 16, 22,
];

// 4-operator algorithm routing bitmasks (ymfm).
let ALGORITHM_OPS: u32[8] = [
    1 | (2 << 1) | (3 << 4),                          // 0: O1->O2->O3->O4
    0 | (5 << 1) | (3 << 4),                          // 1: (O1+O2)->O3->O4
    0 | (2 << 1) | (6 << 4),                          // 2: (O1+(O2->O3))->O4
    1 | (0 << 1) | (7 << 4),                          // 3: ((O1->O2)+O3)->O4
    1 | (0 << 1) | (3 << 4) | (1 << 8),               // 4: (O1->O2)+(O3->O4)
    1 | (1 << 1) | (1 << 4) | (1 << 8) | (1 << 9),    // 5: O1->(O2+O3+O4)
    1 | (0 << 1) | (0 << 4) | (1 << 8) | (1 << 9),    // 6: (O1->O2)+O3+O4
    0 | (0 << 1) | (0 << 4) | (1 << 7) | (1 << 8) | (1 << 9), // 7: O1+O2+O3+O4
];

// OPM DT2 coarse detune deltas in 1/64ths of a semitone.
let DETUNE2_DELTA: i32[4] = [0, 384, 500, 608];

// OPM phase step table for 12 semitones * 64 key fractions (David Viens / ymfm).
let OPM_PHASE_STEP: u32[768] = [
    41568, 41600, 41632, 41664, 41696, 41728, 41760, 41792, 41856, 41888, 41920, 41952, 42016,
    42048, 42080, 42112, 42176, 42208, 42240, 42272, 42304, 42336, 42368, 42400, 42464, 42496,
    42528, 42560, 42624, 42656, 42688, 42720, 42784, 42816, 42848, 42880, 42912, 42944, 42976,
    43008, 43072, 43104, 43136, 43168, 43232, 43264, 43296, 43328, 43392, 43424, 43456, 43488,
    43552, 43584, 43616, 43648, 43712, 43744, 43776, 43808, 43872, 43904, 43936, 43968, 44032,
    44064, 44096, 44128, 44192, 44224, 44256, 44288, 44352, 44384, 44416, 44448, 44512, 44544,
    44576, 44608, 44672, 44704, 44736, 44768, 44832, 44864, 44896, 44928, 44992, 45024, 45056,
    45088, 45152, 45184, 45216, 45248, 45312, 45344, 45376, 45408, 45472, 45504, 45536, 45568,
    45632, 45664, 45728, 45760, 45792, 45824, 45888, 45920, 45984, 46016, 46048, 46080, 46144,
    46176, 46208, 46240, 46304, 46336, 46368, 46400, 46464, 46496, 46528, 46560, 46656, 46688,
    46720, 46752, 46816, 46848, 46880, 46912, 46976, 47008, 47072, 47104, 47136, 47168, 47232,
    47264, 47328, 47360, 47392, 47424, 47488, 47520, 47552, 47584, 47648, 47680, 47744, 47776,
    47808, 47840, 47904, 47936, 48032, 48064, 48096, 48128, 48192, 48224, 48288, 48320, 48384,
    48416, 48448, 48480, 48544, 48576, 48640, 48672, 48736, 48768, 48800, 48832, 48896, 48928,
    48992, 49024, 49088, 49120, 49152, 49184, 49248, 49280, 49344, 49376, 49440, 49472, 49504,
    49536, 49600, 49632, 49696, 49728, 49792, 49824, 49856, 49888, 49952, 49984, 50048, 50080,
    50144, 50176, 50208, 50240, 50304, 50336, 50400, 50432, 50496, 50528, 50560, 50592, 50656,
    50688, 50752, 50784, 50880, 50912, 50944, 50976, 51040, 51072, 51136, 51168, 51232, 51264,
    51328, 51360, 51424, 51456, 51488, 51520, 51616, 51648, 51680, 51712, 51776, 51808, 51872,
    51904, 51968, 52000, 52064, 52096, 52160, 52192, 52224, 52256, 52384, 52416, 52448, 52480,
    52544, 52576, 52640, 52672, 52736, 52768, 52832, 52864, 52928, 52960, 52992, 53024, 53120,
    53152, 53216, 53248, 53312, 53344, 53408, 53440, 53504, 53536, 53600, 53632, 53696, 53728,
    53792, 53824, 53920, 53952, 54016, 54048, 54112, 54144, 54208, 54240, 54304, 54336, 54400,
    54432, 54496, 54528, 54592, 54624, 54688, 54720, 54784, 54816, 54880, 54912, 54976, 55008,
    55072, 55104, 55168, 55200, 55264, 55296, 55360, 55392, 55488, 55520, 55584, 55616, 55680,
    55712, 55776, 55808, 55872, 55936, 55968, 56032, 56064, 56128, 56160, 56224, 56288, 56320,
    56384, 56416, 56480, 56512, 56576, 56608, 56672, 56736, 56768, 56832, 56864, 56928, 56960,
    57024, 57120, 57152, 57216, 57248, 57312, 57376, 57408, 57472, 57536, 57568, 57632, 57664,
    57728, 57792, 57824, 57888, 57952, 57984, 58048, 58080, 58144, 58208, 58240, 58304, 58368,
    58400, 58464, 58496, 58560, 58624, 58656, 58720, 58784, 58816, 58880, 58912, 58976, 59040,
    59072, 59136, 59200, 59232, 59296, 59328, 59392, 59456, 59488, 59552, 59648, 59680, 59744,
    59776, 59840, 59904, 59936, 60000, 60064, 60128, 60160, 60224, 60288, 60320, 60384, 60416,
    60512, 60544, 60608, 60640, 60704, 60768, 60800, 60864, 60928, 60992, 61024, 61088, 61152,
    61184, 61248, 61280, 61376, 61408, 61472, 61536, 61600, 61632, 61696, 61760, 61824, 61856,
    61920, 61984, 62048, 62080, 62144, 62208, 62272, 62304, 62368, 62432, 62496, 62528, 62592,
    62656, 62720, 62752, 62816, 62880, 62944, 62976, 63040, 63104, 63200, 63232, 63296, 63360,
    63424, 63456, 63520, 63584, 63648, 63680, 63744, 63808, 63872, 63904, 63968, 64032, 64096,
    64128, 64192, 64256, 64320, 64352, 64416, 64480, 64544, 64608, 64672, 64704, 64768, 64832,
    64896, 64928, 65024, 65056, 65120, 65184, 65248, 65312, 65376, 65408, 65504, 65536, 65600,
    65664, 65728, 65792, 65856, 65888, 65984, 66016, 66080, 66144, 66208, 66272, 66336, 66368,
    66464, 66496, 66560, 66624, 66688, 66752, 66816, 66848, 66944, 66976, 67040, 67104, 67168,
    67232, 67296, 67328, 67424, 67456, 67520, 67584, 67648, 67712, 67776, 67808, 67904, 67936,
    68000, 68064, 68128, 68192, 68256, 68288, 68384, 68448, 68512, 68544, 68640, 68672, 68736,
    68800, 68896, 68928, 68992, 69056, 69120, 69184, 69248, 69280, 69376, 69440, 69504, 69536,
    69632, 69664, 69728, 69792, 69920, 69952, 70016, 70080, 70144, 70208, 70272, 70304, 70400,
    70464, 70528, 70560, 70656, 70688, 70752, 70816, 70912, 70976, 71040, 71104, 71136, 71232,
    71264, 71360, 71424, 71488, 71552, 71616, 71648, 71744, 71776, 71872, 71968, 72032, 72096,
    72160, 72192, 72288, 72320, 72416, 72480, 72544, 72608, 72672, 72704, 72800, 72832, 72928,
    72992, 73056, 73120, 73184, 73216, 73312, 73344, 73440, 73504, 73568, 73632, 73696, 73728,
    73824, 73856, 73952, 74080, 74144, 74208, 74272, 74304, 74400, 74432, 74528, 74592, 74656,
    74720, 74784, 74816, 74912, 74944, 75040, 75136, 75200, 75264, 75328, 75360, 75456, 75488,
    75584, 75648, 75712, 75776, 75840, 75872, 75968, 76000, 76096, 76224, 76288, 76352, 76416,
    76448, 76544, 76576, 76672, 76736, 76800, 76864, 76928, 77024, 77120, 77152, 77248, 77344,
    77408, 77472, 77536, 77568, 77664, 77696, 77792, 77856, 77920, 77984, 78048, 78144, 78240,
    78272, 78368, 78464, 78528, 78592, 78656, 78688, 78784, 78816, 78912, 78976, 79040, 79104,
    79168, 79264, 79360, 79392, 79488, 79616, 79680, 79744, 79808, 79840, 79936, 79968, 80064,
    80128, 80192, 80256, 80320, 80416, 80512, 80544, 80640, 80768, 80832, 80896, 80960, 80992,
    81088, 81120, 81216, 81280, 81344, 81408, 81472, 81568, 81664, 81696, 81792, 81952, 82016,
    82080, 82144, 82176, 82272, 82304, 82400, 82464, 82528, 82592, 82656, 82752, 82848, 82880,
    82976,
];

// Shared helper functions (used by both OPM and YMF288).
inline fn abs_sin_attenuation(phase: u32) -> u32 {
    var idx = phase & 0x1FF;
    if (idx & 0x100) != 0 { idx = ~idx; }
    return SIN_TABLE[(idx & 0xFF) as i64] as u32;
}

inline fn attenuation_to_volume(atten: u32) -> u32 {
    let shift = atten >> 8;
    if shift >= 16 { return 0; }
    return (POWER_TABLE[(atten & 0xFF) as i64] as u32) >> shift;
}

inline fn attenuation_increment(rate: u32, index: u32) -> u32 {
    return (ATTEN_INC_TABLE[(rate & 63) as i64] >> ((index & 7) * 4)) & 15;
}

inline fn detune_adjustment(detune: u32, keycode: u32) -> i32 {
    let mag = DETUNE_TABLE[((keycode & 31) * 4 + (detune & 3)) as i64] as i32;
    return if (detune & 4) != 0 { -mag } else { mag };
}

inline fn effective_rate(rawrate: u32, ksr: u32) -> u32 {
    if rawrate == 0 { return 0; }
    let r = rawrate + ksr;
    return if r > 63 { 63 } else { r };
}

inline fn clamp_i32(v: i32, lo: i32, hi: i32) -> i32 {
    if v < lo { return lo; }
    if v > hi { return hi; }
    return v;
}

inline fn clamp_i16(v: i32) -> i16 {
    if v < -32768 { return -32768; }
    if v > 32767 { return 32767; }
    return v as! i16;
}

// YM3012 external DAC 3.10 floating-point precision round-trip.
fn roundtrip_fp(value: i32) -> i32 {
    if value < -32768 { return -32768; }
    if value > 32767 { return 32767; }
    let scan = (value ^ (value >> 31)) as! u32;
    var v = scan << 17;
    var clz: i32 = 0;
    if v == 0 {
        clz = 32;
    } else {
        while (v & 0x80000000) == 0 {
            clz += 1;
            v <<= 1;
        }
    }
    var exp = 7 - clz;
    if exp < 1 { exp = 1; }
    let mask: i32 = ((1 as i32) << (exp - 1)) - 1;
    return value & ~mask;
}

// ---- Constants ----

let EG_ATTACK: u8 = 1;
let EG_DECAY: u8 = 2;
let EG_SUSTAIN: u8 = 3;
let EG_RELEASE: u8 = 4;
let EG_QUIET: u16 = 0x380;
let PHASE_STEP_DYNAMIC: u32 = 1;

// Native OPM output rate = 4,000,000 / 64 = 62,500 Hz; host output rate = 44,100 Hz.
let OPM_NATIVE_RATE: u64 = 62500;
let HOST_SAMPLE_RATE: u64 = 44100;
let DEFAULT_FMVOLUME: i32 = 6522; // round(16384 * 10^(-8 / 20))

// ---- X68kOPM state ----

struct X68kOPM {
    // Publicly inspected fields
    irq: bool = false,
    fmvolume: i32 = DEFAULT_FMVOLUME,

    // Register address latch & register file (0x1A holds PM depth from 0x19 bit 7 = 1)
    addr: u8 = 0,
    regdata: u8[256] = [0; 256],

    // Status & timers (in 10 MHz CPU clock ticks; 1 OPM FM sample = 160 CPU ticks)
    status: u8 = 0,
    timer_a_running: bool = false,
    timer_b_running: bool = false,
    timer_a_cnt: i32 = 0,
    timer_b_cnt: i32 = 0,
    total_clocks: u8 = 0,

    // LFO & noise generator
    lfo_counter: u32 = 0,
    lfo_am: u8 = 0,
    noise_lfsr: u32 = 1,
    noise_counter: u8 = 0,
    noise_state: u8 = 0,
    lfo_noise_byte: u8 = 0,

    // FM engine state (8 channels, 32 operators)
    env_counter: u32 = 0,
    active_channels: u32 = 0,
    modified_channels: u32 = 0xFF,
    prepare_count: u32 = 0,

    // Per-channel feedback history
    ch_fb0: i16[8] = [0; 8],
    ch_fb1: i16[8] = [0; 8],
    ch_fb_in: i16[8] = [0; 8],

    // Per-operator live state (indexed by opoffs 0..31: slot*8 + ch)
    op_phase: u32[32] = [0; 32],
    op_env_att: u16[32] = [0x3FF; 32],
    op_env_state: u8[32] = [EG_RELEASE; 32],
    op_key_state: u8[32] = [0; 32],
    op_keyon_live: u8[32] = [0; 32],

    // Per-operator cached register values
    op_phase_step: u32[32] = [0; 32],
    op_total_level: u32[32] = [0; 32],
    op_block_freq: u32[32] = [0; 32],
    op_detune: i32[32] = [0; 32],
    op_multiple: u32[32] = [0; 32],
    op_eg_sustain: u32[32] = [0; 32],
    op_eg_ar: u8[32] = [0; 32],
    op_eg_dr: u8[32] = [0; 32],
    op_eg_sr: u8[32] = [0; 32],
    op_eg_rr: u8[32] = [0; 32],

    // Resampler (62,500 Hz -> 44,100 Hz linear interpolation)
    resample_pos: u64 = 0,
    prev_r: i32 = 0,
    prev_l: i32 = 0,
    curr_r: i32 = 0,
    curr_l: i32 = 0,
}

type ::X68kOPM = opm::X68kOPM;

// ---- Internal OPM helpers ----

fn key_code_to_phase_step(block_freq: u32, delta: i32) -> u32 {
    var blk: u32 = (block_freq >> 10) & 7;
    let kc4: u32 = (block_freq >> 6) & 15;
    let adjusted: u32 = kc4 - ((block_freq >> 8) & 3);
    var eff: i32 = (((adjusted << 6) | (block_freq & 63)) as i32) + delta;
    if eff < 0 {
        eff += 768;
        if blk == 0 { return OPM_PHASE_STEP[0] >> 7; }
        blk -= 1;
    } else if eff >= 768 {
        eff -= 768;
        if eff >= 768 {
            blk += 1;
            eff -= 768;
        }
        if blk >= 7 { return OPM_PHASE_STEP[767]; }
        blk += 1;
    }
    return OPM_PHASE_STEP[eff as i64] >> (blk ^ 7);
}

fn compute_op_phase_step(o: X68kOPM&, ch: i64, op: i64, lfo_raw_pm: i32) -> u32 {
    let dt2 = (o.regdata[0xC0 + op] >> 6) & 3;
    var delta = DETUNE2_DELTA[dt2 as i64];
    let pms = ((o.regdata[0x38 + ch] >> 4) & 7) as i32;
    if pms != 0 {
        if pms < 6 {
            delta += lfo_raw_pm >> (6 - pms);
        } else {
            delta += lfo_raw_pm << (pms - 5);
        }
    }
    var step = key_code_to_phase_step(o.op_block_freq[op], delta);
    step = ((step as i32) + o.op_detune[op]) as! u32;
    return (step * o.op_multiple[op]) >> 1;
}

fn cache_operator(o: X68kOPM&, ch: i64, op: i64) {
    let bf: u32 = (((o.regdata[0x28 + ch] & 0x7F) as u32) << 6) | (((o.regdata[0x30 + ch] >> 2) & 0x3F) as u32);
    o.op_block_freq[op] = bf;
    let keycode: u32 = (bf >> 8) & 31;
    let dt: u32 = ((o.regdata[0x40 + op] >> 4) & 7) as u32;
    o.op_detune[op] = detune_adjustment(dt, keycode);
    var mult: u32 = ((o.regdata[0x40 + op] & 15) as u32) * 2;
    if mult == 0 { mult = 1; }
    o.op_multiple[op] = mult;

    let pm_depth = o.regdata[0x1A] & 0x7F;
    let pms = (o.regdata[0x38 + ch] >> 4) & 7;
    if pm_depth == 0 || pms == 0 {
        o.op_phase_step[op] = compute_op_phase_step(o, ch, op, 0);
    } else {
        o.op_phase_step[op] = PHASE_STEP_DYNAMIC;
    }

    o.op_total_level[op] = ((o.regdata[0x60 + op] & 0x7F) as u32) << 3;
    var sl: u32 = ((o.regdata[0xE0 + op] >> 4) & 15) as u32;
    sl |= (sl + 1) & 0x10;
    o.op_eg_sustain[op] = sl << 5;

    let ksr_shift: u32 = (((o.regdata[0x80 + op] >> 6) & 3) as u32) ^ 3;
    let ksrval: u32 = keycode >> ksr_shift;
    o.op_eg_ar[op] = effective_rate(((o.regdata[0x80 + op] & 31) as u32) * 2, ksrval) as! u8;
    o.op_eg_dr[op] = effective_rate(((o.regdata[0xA0 + op] & 31) as u32) * 2, ksrval) as! u8;
    o.op_eg_sr[op] = effective_rate(((o.regdata[0xC0 + op] & 31) as u32) * 2, ksrval) as! u8;
    o.op_eg_rr[op] = effective_rate(((o.regdata[0xE0 + op] & 15) as u32) * 4 + 2, ksrval) as! u8;
}

fn prepare_operator(o: X68kOPM&, ch: i64, op: i64) -> bool {
    cache_operator(o, ch, op);
    let ks: u8 = if o.op_keyon_live[op] != 0 { 1 } else { 0 };
    if ks != o.op_key_state[op] {
        o.op_key_state[op] = ks;
        if ks != 0 {
            if o.op_env_state[op] != EG_ATTACK {
                o.op_env_state[op] = EG_ATTACK;
                o.op_phase[op] = 0;
                if o.op_eg_ar[op] >= 62 { o.op_env_att[op] = 0; }
            }
        } else {
            if o.op_env_state[op] < EG_RELEASE {
                o.op_env_state[op] = EG_RELEASE;
            }
        }
    }
    // Clear CSM keyon bit after triggering
    o.op_keyon_live[op] &= ~4;
    return o.op_env_state[op] != EG_RELEASE || o.op_env_att[op] < EG_QUIET;
}

fn clock_noise_and_lfo(o: X68kOPM&) -> i32 {
    let freq: u32 = ((o.regdata[0x0F] & 31) as u32) ^ 31;
    for _ in 2 {
        o.noise_lfsr <<= 1;
        let fb = ((o.noise_lfsr >> 17) ^ (o.noise_lfsr >> 14) ^ 1) & 1;
        o.noise_lfsr |= fb;
        let prev = o.noise_counter as u32;
        o.noise_counter = (o.noise_counter + 1) as! u8;
        if prev >= freq {
            o.noise_counter = 0;
            o.noise_state = ((o.noise_lfsr >> 17) & 1) as! u8;
        }
    }

    let rate = o.regdata[0x18] as u32;
    o.lfo_counter = o.lfo_counter + ((0x10 | (rate & 15)) << (rate >> 4));
    if (o.regdata[0x01] & 2) != 0 {
        o.lfo_counter = 0;
    }

    let lfo: u32 = (o.lfo_counter >> 22) & 0xFF;
    let wf = o.regdata[0x1B] & 3;
    var am: i32 = 0;
    var pm: i32 = 0;
    if wf == 0 {
        // Sawtooth
        am = (lfo ^ 0xFF) as i32;
        pm = (lfo as! i8) as i32;
    } else if wf == 1 {
        // Square
        am = if (lfo & 0x80) != 0 { 0 } else { 0xFF };
        pm = ((am ^ 0x80) as! i8) as i32;
    } else if wf == 2 {
        // Triangle
        let t = if (lfo & 0x80) != 0 { (lfo << 1) & 0xFF } else { ((lfo ^ 0xFF) << 1) & 0xFF };
        am = t as i32;
        let p = if (lfo & 0x40) != 0 { t } else { (~t) & 0xFF };
        pm = (p as! i8) as i32;
    } else {
        // Noise
        let n = ((o.noise_lfsr >> 17) & 0xFF) as u32;
        am = n as i32;
        pm = (n as! i8) as i32;
    }

    let am_depth = (o.regdata[0x19] & 0x7F) as i32;
    let pm_depth = (o.regdata[0x1A] & 0x7F) as i32;
    o.lfo_am = ((am * am_depth) >> 7) as! u8;
    return (pm * pm_depth) >> 7;
}

fn clock_operator(o: X68kOPM&, ch: i64, op: i64, env_counter: u32, lfo_raw_pm: i32) {
    if (env_counter & 3) == 0 {
        let ec = env_counter >> 2;
        var st = o.op_env_state[op];
        if st == EG_ATTACK && o.op_env_att[op] == 0 {
            st = EG_DECAY;
            o.op_env_state[op] = st;
        }
        if st == EG_DECAY && (o.op_env_att[op] as u32) >= o.op_eg_sustain[op] {
            st = EG_SUSTAIN;
            o.op_env_state[op] = st;
        }
        var rate: u32 = 0;
        if st == EG_ATTACK { rate = o.op_eg_ar[op] as u32; }
        else if st == EG_DECAY { rate = o.op_eg_dr[op] as u32; }
        else if st == EG_SUSTAIN { rate = o.op_eg_sr[op] as u32; }
        else { rate = o.op_eg_rr[op] as u32; }

        let rate_shift = rate >> 2;
        let shifted = ec << rate_shift;
        if (shifted & 0x7FF) == 0 {
            let bit_pos: u32 = if rate_shift <= 11 { 11 } else { rate_shift };
            let rel_bits = (shifted >> bit_pos) & 7;
            let inc = attenuation_increment(rate, rel_bits);
            if st == EG_ATTACK {
                if rate < 62 {
                    let not_att: u32 = ~(o.op_env_att[op] as u32);
                    o.op_env_att[op] = (o.op_env_att[op] as u32 + ((not_att * inc) >> 4)) as! u16;
                }
            } else {
                var att = (o.op_env_att[op] as u32) + inc;
                if att >= 0x400 { att = 0x3FF; }
                o.op_env_att[op] = att as! u16;
            }
        }
    }

    var step = o.op_phase_step[op];
    if step == PHASE_STEP_DYNAMIC {
        step = compute_op_phase_step(o, ch, op, lfo_raw_pm);
    }
    o.op_phase[op] = o.op_phase[op] + step;
}

inline fn op_effective_atten(o: X68kOPM&, op: i64, am_offset: u32) -> u32 {
    var res = o.op_env_att[op] as u32;
    if (o.regdata[0xA0 + op] & 0x80) != 0 {
        res += am_offset;
    }
    res += o.op_total_level[op];
    return if res > 0x3FF { 0x3FF } else { res };
}

fn op_compute_volume(o: X68kOPM&, op: i64, phase: u32, am_offset: u32) -> i32 {
    if o.op_env_att[op] > EG_QUIET { return 0; }
    let sin_att = abs_sin_attenuation(phase);
    let env_att = op_effective_atten(o, op, am_offset) << 2;
    let vol = attenuation_to_volume(sin_att + env_att) as i32;
    return if (phase & 0x200) != 0 { -vol } else { vol };
}

fn op_compute_noise_volume(o: X68kOPM&, op: i64, am_offset: u32) -> i32 {
    if o.op_env_att[op] > EG_QUIET { return 0; }
    let env_att = op_effective_atten(o, op, am_offset) << 2;
    let vol = attenuation_to_volume(env_att) as i32;
    return if o.noise_state != 0 { -vol } else { vol };
}

// Advance OPM FM engine by 1 native sample (62,500 Hz) and return (right, left).
fn step_sample(o: X68kOPM&) -> i32, i32 {
    o.total_clocks = (o.total_clocks + 1) as! u8;
    if o.modified_channels != 0 || o.prepare_count >= 4096 {
        o.active_channels = 0;
        for ch in 8 {
            let p0 = prepare_operator(o, ch, ch);
            let p1 = prepare_operator(o, ch, ch + 16);
            let p2 = prepare_operator(o, ch, ch + 8);
            let p3 = prepare_operator(o, ch, ch + 24);
            if p0 || p1 || p2 || p3 {
                o.active_channels |= (1 as u32) << (ch as u32);
            }
        }
        o.modified_channels = 0;
        o.prepare_count = 0;
    } else {
        o.prepare_count += 1;
    }

    // EG clock divider = 3
    o.env_counter += 1;
    if (o.env_counter & 3) == 3 {
        o.env_counter += 1;
    }

    let lfo_raw_pm = clock_noise_and_lfo(o);

    for ch in 8 {
        o.ch_fb0[ch] = o.ch_fb1[ch];
        o.ch_fb1[ch] = o.ch_fb_in[ch];
        clock_operator(o, ch, ch, o.env_counter, lfo_raw_pm);
        clock_operator(o, ch, ch + 16, o.env_counter, lfo_raw_pm);
        clock_operator(o, ch, ch + 8, o.env_counter, lfo_raw_pm);
        clock_operator(o, ch, ch + 24, o.env_counter, lfo_raw_pm);
    }

    var out_r: i32 = 0;
    var out_l: i32 = 0;
    let noise_on = (o.regdata[0x0F] & 0x80) != 0;

    for ch in 8 {
        if (o.active_channels & ((1 as u32) << (ch as u32))) == 0 { continue; }
        // Operator mapping for OPM: O1=ch, O2=ch+16, O3=ch+8, O4=ch+24
        let op0 = ch;
        let op1 = ch + 16;
        let op2 = ch + 8;
        let op3 = ch + 24;

        let ams = (o.regdata[0x38 + ch] & 3) as u32;
        let am_offset: u32 = if ams == 0 { 0 } else { (o.lfo_am as u32) << (ams - 1) };

        let pan_fb_alg = o.regdata[0x20 + ch];
        let fb = ((pan_fb_alg >> 3) & 7) as u32;
        var opmod: i32 = 0;
        if fb != 0 {
            opmod = ((o.ch_fb0[ch] as i32) + (o.ch_fb1[ch] as i32)) >> (10 - fb);
        }
        let op1val = op_compute_volume(o, op0, (o.op_phase[op0] >> 10) + (opmod as! u32), am_offset);
        o.ch_fb_in[ch] = op1val as! i16;

        if (pan_fb_alg & 0xC0) == 0 { continue; }

        let alg_ops = ALGORITHM_OPS[(pan_fb_alg & 7) as i64];
        var opout: i32[8] = [0; 8];
        opout[1] = op1val;

        opmod = opout[(alg_ops & 1) as i64] >> 1;
        opout[2] = op_compute_volume(o, op1, (o.op_phase[op1] >> 10) + (opmod as! u32), am_offset);
        opout[5] = opout[1] + opout[2];

        opmod = opout[((alg_ops >> 1) & 7) as i64] >> 1;
        opout[3] = op_compute_volume(o, op2, (o.op_phase[op2] >> 10) + (opmod as! u32), am_offset);
        opout[6] = opout[1] + opout[3];
        opout[7] = opout[2] + opout[3];

        var res: i32 = 0;
        if noise_on && ch == 7 {
            res = op_compute_noise_volume(o, op3, am_offset);
        } else {
            opmod = opout[((alg_ops >> 4) & 7) as i64] >> 1;
            res = op_compute_volume(o, op3, (o.op_phase[op3] >> 10) + (opmod as! u32), am_offset);
        }

        if (alg_ops & (1 << 7)) != 0 { res = clamp_i32(res + opout[1], -32768, 32767); }
        if (alg_ops & (1 << 8)) != 0 { res = clamp_i32(res + opout[2], -32768, 32767); }
        if (alg_ops & (1 << 9)) != 0 { res = clamp_i32(res + opout[3], -32768, 32767); }

        if (pan_fb_alg & 0x40) != 0 { out_r += res; }
        if (pan_fb_alg & 0x80) != 0 { out_l += res; }
    }

    return roundtrip_fp(out_r), roundtrip_fp(out_l);
}

fn reload_timer_a(o: X68kOPM&) {
    let ta: i32 = ((o.regdata[0x10] as i32) << 2) | ((o.regdata[0x11] & 3) as i32);
    // 1 timer A unit = 64 OPM clocks = 160 CPU clocks (at 10 MHz)
    o.timer_a_cnt = (1024 - ta) * 160;
}

fn reload_timer_b(o: X68kOPM&) {
    let tb: i32 = o.regdata[0x12] as i32;
    // 1 timer B unit = 16 * 64 OPM clocks = 2560 CPU clocks (at 10 MHz)
    o.timer_b_cnt = (256 - tb) * 2560;
}

fn write_reg(o: X68kOPM&, reg: u8, data: u8) {
    let idx = reg as i64;
    if reg == 0x14 {
        o.modified_channels = 0xFF;
        o.regdata[0x14] = data;
        if (data & 0x10) != 0 { o.status &= ~0x01; }
        if (data & 0x20) != 0 { o.status &= ~0x02; }
        let load_a = (data & 0x01) != 0;
        let load_b = (data & 0x02) != 0;
        if load_a && !o.timer_a_running {
            o.timer_a_running = true;
            reload_timer_a(o);
        } else if !load_a {
            o.timer_a_running = false;
        }
        if load_b && !o.timer_b_running {
            o.timer_b_running = true;
            reload_timer_b(o);
        } else if !load_b {
            o.timer_b_running = false;
        }
        return;
    }

    o.modified_channels = 0xFF;
    if reg == 0x19 {
        if (data & 0x80) != 0 {
            o.regdata[0x1A] = data;
        } else {
            o.regdata[0x19] = data;
        }
    } else if reg != 0x1A {
        o.regdata[idx] = data;
    }

    if reg == 0x08 {
        let ch = (data & 7) as i64;
        let mask = (data >> 3) & 15;
        // OPM slot order in reg 0x08: bit0=O1(ch), bit1=O2(ch+16), bit2=O3(ch+8), bit3=O4(ch+24)
        let ops: i64[4] = [ch, ch + 16, ch + 8, ch + 24];
        for s in 4 {
            let op = ops[s];
            if ((mask >> (s as u8)) & 1) != 0 {
                o.op_keyon_live[op] |= 1;
            } else {
                o.op_keyon_live[op] &= ~1;
            }
        }
    }
}

// ---- Public X68kOPM API ----

fn power_on(o: X68kOPM&) {
    o.fmvolume = DEFAULT_FMVOLUME;
    machine_reset(o);
}

fn machine_reset(o: X68kOPM&) {
    o.addr = 0;
    for i in 256 { o.regdata[i] = 0; }
    for ch in 8 { o.regdata[0x20 + ch] = 0xC0; }
    o.status = 0;
    o.irq = false;
    o.timer_a_running = false;
    o.timer_b_running = false;
    o.timer_a_cnt = 0;
    o.timer_b_cnt = 0;
    o.total_clocks = 0;
    o.lfo_counter = 0;
    o.lfo_am = 0;
    o.noise_lfsr = 1;
    o.noise_counter = 0;
    o.noise_state = 0;
    o.env_counter = 0;
    o.active_channels = 0;
    o.modified_channels = 0xFF;
    o.prepare_count = 0;
    for ch in 8 {
        o.ch_fb0[ch] = 0;
        o.ch_fb1[ch] = 0;
        o.ch_fb_in[ch] = 0;
    }
    for op in 32 {
        o.op_phase[op] = 0;
        o.op_env_att[op] = 0x3FF;
        o.op_env_state[op] = EG_RELEASE;
        o.op_key_state[op] = 0;
        o.op_keyon_live[op] = 0;
        o.op_phase_step[op] = 0;
        o.op_total_level[op] = 0;
        o.op_block_freq[op] = 0;
        o.op_detune[op] = 0;
        o.op_multiple[op] = 1;
        o.op_eg_sustain[op] = 0;
        o.op_eg_ar[op] = 0;
        o.op_eg_dr[op] = 0;
        o.op_eg_sr[op] = 0;
        o.op_eg_rr[op] = 0;
    }
    o.resample_pos = 0;
    o.prev_r = 0;
    o.prev_l = 0;
    o.curr_r = 0;
    o.curr_l = 0;
}

fn write_io(o: X68kOPM&, port: u32, data: u8) {
    if (port & 1) == 0 {
        o.addr = data;
    } else {
        write_reg(o, o.addr, data);
    }
}

fn read_status(o: X68kOPM&) -> u8 {
    return o.status & 0x03;
}

fn count2(o: X68kOPM&, clock: u32) {
    let clk = clock as i32;
    if o.timer_a_running {
        o.timer_a_cnt -= clk;
        if o.timer_a_cnt <= 0 {
            let ta: i32 = ((o.regdata[0x10] as i32) << 2) | ((o.regdata[0x11] & 3) as i32);
            let period = (1024 - ta) * 160;
            while o.timer_a_cnt <= 0 { o.timer_a_cnt += period; }
            if (o.regdata[0x14] & 0x04) != 0 {
                let prev = o.status;
                o.status |= 0x01;
                if (prev & 0x03) == 0 { o.irq = true; }
            }
            // CSM mode key-on trigger
            if (o.regdata[0x14] & 0x80) != 0 {
                for op in 32 { o.op_keyon_live[op] |= 4; }
                o.modified_channels = 0xFF;
            }
        }
    }
    if o.timer_b_running {
        o.timer_b_cnt -= clk;
        if o.timer_b_cnt <= 0 {
            let tb: i32 = o.regdata[0x12] as i32;
            let period = (256 - tb) * 2560;
            while o.timer_b_cnt <= 0 { o.timer_b_cnt += period; }
            if (o.regdata[0x14] & 0x08) != 0 {
                let prev = o.status;
                o.status |= 0x02;
                if (prev & 0x03) == 0 { o.irq = true; }
            }
        }
    }
}

fn mix(o: X68kOPM&, samples: i16[:]) {
    let count = samples.len / 2;
    if count <= 0 { return; }

    // If nothing has been modified and no channel is active, leave samples untouched.
    if o.modified_channels == 0 && o.active_channels == 0 && o.curr_r == 0 && o.curr_l == 0 && o.prev_r == 0 && o.prev_l == 0 {
        return;
    }

    let vol = o.fmvolume;
    for i in count {
        o.resample_pos += OPM_NATIVE_RATE;
        while o.resample_pos >= HOST_SAMPLE_RATE {
            o.resample_pos -= HOST_SAMPLE_RATE;
            o.prev_r = o.curr_r;
            o.prev_l = o.curr_l;
            let nr, nl = step_sample(o);
            o.curr_r = nr;
            o.curr_l = nl;
        }
        // Linear interpolation between prev and curr
        let frac = o.resample_pos as i64;
        let denom = HOST_SAMPLE_RATE as i64;
        let sr = (o.prev_r as i64 + ((o.curr_r - o.prev_r) as i64) * frac / denom) as i32;
        let sl = (o.prev_l as i64 + ((o.curr_l - o.prev_l) as i64) * frac / denom) as i32;

        // Match fmgen/px68k -8 dB default volume (fmvolume = 6522, 0.0 dB vs reference)
        let mr = (sr * vol) >> 14;
        let ml = (sl * vol) >> 14;
        if mr != 0 {
            samples[i * 2] = clamp_i16((samples[i * 2] as i32) + mr);
        }
        if ml != 0 {
            samples[i * 2 + 1] = clamp_i16((samples[i * 2 + 1] as i32) + ml);
        }
    }
}
