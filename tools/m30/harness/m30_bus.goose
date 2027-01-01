// 試験用のバス: 4 GB の番地空間。書いていない番地は種から作る値、書いた番地は控えから読む。
namespace m30;

let HN = 8192;

struct TestBus {
    seed: u32 = 0,
    ck: u32[8192] = [0; 8192], cv: u8[8192] = [0; 8192], cu: bool[8192] = [false; 8192],
    wk: u32[8192] = [0; 8192], wv: u8[8192] = [0; 8192], wu: bool[8192] = [false; 8192],
    worder: u32[8192] = [0; 8192],
    nw: i32 = 0,
    // 照合用の失敗の窓: $BEEFxxxx はバスエラー、$BEEDxxxx はアドレスエラー、$BEEBxxxx は書き込みだけバスエラー。
    fault: i32 = 0,          // 0 なし、1 バスエラー、2 アドレスエラー
    faddr: u32 = 0,
    fwrite: bool = false,
}
type ::M68kMMU = m30::TestBus;

fn find_c(m: M68kMMU&, a: u32) -> i32 {
    var h: i32 = ((a * 2654435761) & 8191) as! i32;
    while m.cu[h] && m.ck[h] != a { h = (h + 1) & 8191; }
    return h;
}
fn find_w(m: M68kMMU&, a: u32) -> i32 {
    var h: i32 = ((a * 2654435761) & 8191) as! i32;
    while m.wu[h] && m.wk[h] != a { h = (h + 1) & 8191; }
    return h;
}
fn fill(m: M68kMMU&, a: u32) -> u32 {
    var x = a * 0x9E3779B1 ^ m.seed;
    x ^= x >> 15; x *= 0x85EBCA77; x ^= x >> 13; x *= 0xC2B2AE3D; x ^= x >> 16;
    return x & 0xFF;
}
fn put_code(m: M68kMMU&, a: u32, v: u32) {
    let h = find_c(m, a);
    m.cu[h] = true; m.ck[h] = a; m.cv[h] = (v & 0xFF) as! u8;
}
// 失敗の窓に当たったら記録して true。失敗のあとの読み書きは捨てる。
fn tb_fault(m: M68kMMU&, a: u32, write: bool) -> bool {
    if m.fault != 0 { return true; }
    let k = a >> 16;
    if k == 0xBEEB && !write { return false; }   // $BEEBxxxx は書き込みだけバスエラー
    if k != 0xBEEF && k != 0xBEED && k != 0xBEEB { return false; }
    m.fault = if k == 0xBEED { 2 } else { 1 };
    m.faddr = a & 0xFFFFFF;
    m.fwrite = write;
    return true;
}
fn tb_rd(m: M68kMMU&, a: u32) -> u32 {
    if tb_fault(m, a, false) { return 0; }
    let h = find_w(m, a);
    if m.wu[h] { return m.wv[h]; }
    let k = find_c(m, a);
    if m.cu[k] { return m.cv[k]; }
    return fill(m, a);
}
fn tb_wr(m: M68kMMU&, a: u32, v: u32) {
    if tb_fault(m, a, true) { return; }
    let h = find_w(m, a);
    if !m.wu[h] { m.wu[h] = true; m.wk[h] = a; m.worder[m.nw] = a; m.nw += 1; }
    m.wv[h] = (v & 0xFF) as! u8;
}

fn bus_r8(m: M68kMMU&, a: u32) -> u32 { return tb_rd(m, a); }
fn bus_r16(m: M68kMMU&, a: u32) -> u32 { return (tb_rd(m, a) << 8) | tb_rd(m, a + 1); }
fn bus_r32(m: M68kMMU&, a: u32) -> u32 { return (bus_r16(m, a) << 16) | bus_r16(m, a + 2); }
fn bus_w8(m: M68kMMU&, a: u32, v: u32) { tb_wr(m, a, v); }
fn bus_w16(m: M68kMMU&, a: u32, v: u32) { tb_wr(m, a, v >> 8); tb_wr(m, a + 1, v); }
fn bus_w32(m: M68kMMU&, a: u32, v: u32) { bus_w16(m, a, v >> 16); bus_w16(m, a + 2, v); }
fn bus_fetch16(m: M68kMMU&, a: u32) -> u32 { return bus_r16(m, a); }
fn bus_fetch32(m: M68kMMU&, a: u32) -> u32 { return bus_r32(m, a); }
fn bus_begin(m: M68kMMU&, sup: bool) {}
fn bus_fault(m: M68kMMU&) -> bool { return m.fault != 0; }
fn bus_fault_aerr(m: M68kMMU&) -> bool { return m.fault == 2; }
fn bus_fault_addr(m: M68kMMU&) -> u32 { return m.faddr; }
fn bus_fault_write(m: M68kMMU&) -> bool { return m.fwrite; }
fn bus_clear_fault(m: M68kMMU&) { m.fault = 0; }
// 68060 の MMU のアクセスエラー (m60_mmu.goose)。3 は物理のバスの失敗と分けるため。
fn bus_raise_mmu(m: M68kMMU&, a: u32, write: bool) { if m.fault == 0 { m.fault = 3; m.faddr = a; m.fwrite = write; } }
fn bus_fault_mmu(m: M68kMMU&) -> bool { return m.fault == 3; }
fn bus_set_fc(m: M68kMMU&, fc: u32) {}
fn bus_reset_devices(m: M68kMMU&) {}
