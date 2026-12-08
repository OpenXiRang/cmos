"""cmos behavior testbench: verifies MC146818 BCD rollover, alarm IRQ, REG_C read-to-clear, and NVRAM R/W."""
import json
import pathlib
import sys

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
out.mkdir(parents=True, exist_ok=True)
cfg = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
label = cfg.get("label", "")
k = cfg.get("knobs") or {}
nbytes = int(k.get("nvramBytes", 64))
bcd = bool(k.get("bcd", True))

txt = f'''package Cmos{label}Tb;

import ConfigReg::*;
import RegIf::*;
import Cmos::*;

(* synthesize *)
module mkCmos{label}Tb(Empty);
  CmosIfc#(8, 32, {nbytes}) dut <- mkCmos(CmosCfg {{ bcd: {str(bcd).title()} }});
  Reg#(Bit#(12)) cyc <- mkConfigReg(0);
  Reg#(Bool) bad <- mkReg(False);

  rule tick;
    cyc <= cyc + 1;
    if (cyc > 1000) begin $display("TIMEOUT"); $finish(1); end
  endrule

  rule step (cyc >= 2 && cyc[0] == 0);
    Bool failNow = False;
    case (cyc >> 1)
      1: begin
        let x <- dut.regs.access(RegReq {{ addr: 8'hF4, write: False, wdata: 0, wstrb: 4'hF }});
        if (x.rdata != 32'h0600_0058) begin $display("FAIL arch_id=%08h", x.rdata); failNow = True; end
      end
      2: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h20, write: True, wdata: 32'd4, wstrb: 4'hF }}); // tick every 4 cyc
      end
      3: begin
        // Set alarm sec to 00 first
        let _ <- dut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h01, wstrb: 4'hF }});
      end
      4: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h04, write: True, wdata: 32'h00, wstrb: 4'hF }});
      end
      5: begin
        // Enable alarm IRQ (AIE bit5) in REG_B (0x0B)
        let _ <- dut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h0B, wstrb: 4'hF }});
      end
      6: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h04, write: True, wdata: {0x22 if bcd else 0x26}, wstrb: 4'hF }});
      end
      7: begin
        // Now arm sec to 58 (0x58 in BCD, 58 in bin) right before rollover
        let _ <- dut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h00, wstrb: 4'hF }});
      end
      8: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h04, write: True, wdata: {0x58 if bcd else 58}, wstrb: 4'hF }});
      end
      15: begin
        let m <- dut.regs.access(RegReq {{ addr: 8'h14, write: False, wdata: 0, wstrb: 4'hF }});
        if (m.rdata < 1 || !dut.irq) begin $display("FAIL rollover min=%08h irq=%0d", m.rdata, dut.irq); failNow = True; end
      end
      16: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h0C, wstrb: 4'hF }});
      end
      17: begin
        // Reading REG_C via 0x04 clears IRQF and irq
        let c <- dut.regs.access(RegReq {{ addr: 8'h04, write: False, wdata: 0, wstrb: 4'hF }});
        if (c.rdata[5] != 1'b1) begin $display("FAIL AF=%08h", c.rdata); failNow = True; end
      end
      19: begin
        if (dut.irq) begin $display("FAIL REG_C clr"); failNow = True; end
        let _ <- dut.regs.access(RegReq {{ addr: 8'h00, write: True, wdata: 32'h14, wstrb: 4'hF }});
      end
      20: begin
        let _ <- dut.regs.access(RegReq {{ addr: 8'h04, write: True, wdata: 32'h7E, wstrb: 4'hF }});
      end
      22: begin
        let d <- dut.regs.access(RegReq {{ addr: 8'h04, write: False, wdata: 0, wstrb: 4'hF }});
        if (d.rdata != 32'h7E) begin $display("FAIL NVRAM=%08h", d.rdata); failNow = True; end
        if (bad || failNow) $finish(1);
        $display("PASS cmos");
        $finish(0);
      end
    endcase
    if (failNow) bad <= True;
  endrule
endmodule
endpackage
'''
(out / f"Cmos{label}Tb.bsv").write_text(txt, encoding="utf-8")
