package Cmos;

import Vector::*;
import ConfigReg::*;
import RegIf::*;
import CmosRegs::*;

typedef struct {
  Bool bcd;
} CmosCfg;

interface CmosIfc#(numeric type aw, numeric type dw, numeric type nvramBytes);
  interface RegIf#(aw, dw) regs;
  (* always_ready *) method Bool irq;
endinterface

function Bit#(8) incRtcField(Bit#(8) v, Bit#(8) limit, Bool isBcd);
  if (!isBcd) begin
    return (v >= limit) ? 8'h00 : (v + 1);
  end else begin
    Bit#(4) lo = v[3:0];
    Bit#(4) hi = v[7:4];
    if (v >= limit) return 8'h00;
    else if (lo >= 4'd9) return { hi + 1, 4'd0 };
    else return { hi, lo + 1 };
  end
endfunction

module mkCmos#(CmosCfg cfg)(CmosIfc#(aw, dw, nvramBytes))
    provisos (Mul#(TDiv#(dw, 8), 8, dw), Add#(_a, 8, aw),
              Add#(_w0, 8, dw), Add#(_w1, 32, dw),
              Add#(_idx, TLog#(nvramBytes), 32));

  CmosRegsIfc#(aw, dw) r <- mkCmosRegs;

  Integer nBytes = valueOf(nvramBytes);
  Vector#(nvramBytes, Reg#(Bit#(8))) nvram <- replicateM(mkConfigReg(0));

  Reg#(Bit#(8))  secR   <- mkConfigReg(0);
  Reg#(Bit#(8))  secAlm <- mkConfigReg(8'hFF);
  Reg#(Bit#(8))  minR   <- mkConfigReg(0);
  Reg#(Bit#(8))  minAlm <- mkConfigReg(8'hFF);
  Reg#(Bit#(8))  hrR    <- mkConfigReg(0);
  Reg#(Bit#(8))  hrAlm  <- mkConfigReg(8'hFF);
  Reg#(Bit#(8))  regAR  <- mkConfigReg(8'h26);
  Reg#(Bit#(8))  regBR  <- mkConfigReg(cfg.bcd ? 8'h02 : 8'h06);
  Reg#(Bit#(8))  regCR  <- mkConfigReg(0);
  Reg#(Bit#(32)) cntR   <- mkConfigReg(0);

  Reg#(Bool)     cmosWrP[2]   <- mkCReg(2, False);
  Reg#(Bit#(7))  cmosWrIdx[2] <- mkCReg(2, 0);
  Reg#(Bit#(8))  cmosWrVal[2] <- mkCReg(2, 0);
  Reg#(Bool)     cmosClrCP[2] <- mkCReg(2, False);

  Bit#(7) idx7 = r.index[6:0];
  function Bit#(8) readCmos(Bit#(7) a);
    case (a)
      7'h00: return secR;
      7'h01: return secAlm;
      7'h02: return minR;
      7'h03: return minAlm;
      7'h04: return hrR;
      7'h05: return hrAlm;
      7'h0A: return regAR;
      7'h0B: return regBR;
      7'h0C: return regCR;
      7'h0D: return 8'h80; // VRT=1
      default: begin
        Bit#(32) a32 = zeroExtend(a);
        Bit#(TLog#(nvramBytes)) nvIdx = truncate(a32);
        return (a32 < fromInteger(nBytes)) ? nvram[nvIdx] : 8'h00;
      end
    endcase
  endfunction

  Bit#(8) curVal = readCmos(idx7);

  (* no_implicit_conditions, fire_when_enabled *)
  rule drive_regs;
    Bit#(16) nb16 = fromInteger(nBytes);
    r.arch_id_in(32'h0600_0058);
    r.cap_in({ 15'b0, pack(cfg.bcd), nb16 });
    r.version_in(32'h0001_0000);
    r.data_rd_in({ 24'b0, curVal });
    r.sec_in({ 24'b0, secR });
    r.min_in({ 24'b0, minR });
    r.reg_c_in({ 24'b0, regCR });
  endrule

  rule step_rtc;
    Bool isBcd = (regBR[2] == 1'b0);
    Bit#(32) divTop = (r.tick_div == 0) ? 32'd8 : r.tick_div;
    Bit#(8) nxRegC = cmosClrCP[0] ? 8'h00 : regCR;
    if (cmosClrCP[0]) cmosClrCP[0] <= False;

    if (cmosWrP[0]) begin
      cmosWrP[0] <= False;
      Bit#(8) v = cmosWrVal[0];
      case (cmosWrIdx[0])
        7'h00: secR   <= v;
        7'h01: secAlm <= v;
        7'h02: minR   <= v;
        7'h03: minAlm <= v;
        7'h04: hrR    <= v;
        7'h05: hrAlm  <= v;
        7'h0A: regAR  <= v;
        7'h0B: regBR  <= v;
        default: begin
          Bit#(32) a32 = zeroExtend(cmosWrIdx[0]);
          Bit#(TLog#(nvramBytes)) nvIdx = truncate(a32);
          if (a32 < fromInteger(nBytes)) nvram[nvIdx] <= v;
        end
      endcase
    end else if (regBR[7] == 1'b0) begin
      if (cntR + 1 >= divTop) begin
        cntR <= 0;
        Bit#(8) lim59 = isBcd ? 8'h59 : 8'd59;
        Bit#(8) lim23 = isBcd ? 8'h23 : 8'd23;
        Bit#(8) nxSec = incRtcField(secR, lim59, isBcd);
        Bit#(8) nxMin = (nxSec == 0) ? incRtcField(minR, lim59, isBcd) : minR;
        Bit#(8) nxHr  = (nxSec == 0 && nxMin == 0) ? incRtcField(hrR, lim23, isBcd) : hrR;
        secR <= nxSec;
        minR <= nxMin;
        hrR  <= nxHr;
        nxRegC = nxRegC | 8'h10; // UF update-ended
        Bool almHit = (nxSec == secAlm) && (nxMin == minAlm || minAlm == 8'hFF) && (nxHr == hrAlm || hrAlm == 8'hFF);
        if (almHit) nxRegC = nxRegC | 8'h20;
      end else begin
        cntR <= cntR + 1;
      end
    end

    if (((nxRegC[5] & regBR[5]) | (nxRegC[4] & regBR[4])) == 1'b1)
      nxRegC = nxRegC | 8'h80;
    else
      nxRegC = nxRegC & ~8'h80;
    regCR <= nxRegC;
  endrule

  interface RegIf regs;
    method ActionValue#(RegRsp#(dw)) access(RegReq#(aw, dw) req);
      Bit#(8) a = truncate(req.addr);
      if (a == 8'h04) begin
        if (!req.write) begin
          if (idx7 == 7'h0C) cmosClrCP[1] <= True;
          return RegRsp { rdata: zeroExtend(curVal), err: False };
        end else begin
          cmosWrP[1]   <= True;
          cmosWrIdx[1] <= idx7;
          cmosWrVal[1] <= truncate(req.wdata);
          let rsp <- r.regs.access(req);
          return rsp;
        end
      end else begin
        let rsp <- r.regs.access(req);
        return rsp;
      end
    endmethod
  endinterface

  method Bool irq = (regCR[7] == 1'b1);
endmodule

endpackage
