// Pre-analysis seeding for a raw Cortex-M image: RAM/peripheral blocks, vector handlers,
// and functions reached only through pointer tables (odd in-image pointers to a push prologue).
import ghidra.app.script.GhidraScript;
import ghidra.app.cmd.disassemble.ArmDisassembleCommand;
import ghidra.program.model.address.*;
import ghidra.program.model.mem.*;
import ghidra.program.model.symbol.SourceType;

public class SeedCortexM extends GhidraScript {
    private void block(String name, long start, long len, boolean vol) throws Exception {
        Memory mem = currentProgram.getMemory();
        Address a = toAddr(start);
        if (mem.getBlock(a) != null) return;
        MemoryBlock b = mem.createUninitializedBlock(name, a, len, false);
        b.setRead(true); b.setWrite(true); b.setExecute(false); b.setVolatile(vol);
    }
    private boolean seed(long target) throws Exception {
        Address a = toAddr(target & ~1L);
        if (getFunctionAt(a) != null) return false;
        ArmDisassembleCommand cmd = new ArmDisassembleCommand(a, null, true);
        cmd.applyTo(currentProgram, monitor);
        return createFunction(a, null) != null;
    }
    @Override
    public void run() throws Exception {
        Memory mem = currentProgram.getMemory();
        MemoryBlock img = mem.getBlocks()[0];
        long base = img.getStart().getOffset(), size = img.getSize();
        block("SRAM", 0x20000000L, 0x10000L, false);
        block("PERIPH", 0x40000000L, 0x24000L, true);
        block("PERIPH_BB", 0x42000000L, 0x2000000L, true);
        block("FSMC_BANK1", 0x60000000L, 0x8000000L, true);
        block("FSMC_REG", 0xA0000000L, 0x1000L, true);
        block("PPB", 0xE0000000L, 0x100000L, true);
        block("SYSMEM", 0x1FFFF000L, 0x1000L, false);
        int nvec = 0, nptr = 0;
        for (int i = 1; i < 76; i++) {
            long v = mem.getInt(toAddr(base + 4L * i)) & 0xffffffffL;
            if ((v & 1) == 1 && v >= base && v < base + size && seed(v)) nvec++;
        }
        for (long off = 0x130; off + 4 <= size; off += 4) {
            long v = mem.getInt(toAddr(base + off)) & 0xffffffffL;
            if ((v & 1) == 0 || v < base + 0x130 || v >= base + size - 4) continue;
            long t = v & ~1L;
            int h0 = mem.getShort(toAddr(t)) & 0xffff;
            int h1 = mem.getShort(toAddr(t + 2)) & 0xffff;
            boolean push16 = (h0 & 0xff00) == 0xb500;                 // push {..., lr}
            boolean push32 = h0 == 0xe92d && (h1 & 0x4000) != 0;      // stmdb sp!, {..., lr}
            if ((push16 || push32) && seed(v)) nptr++;
        }
        println("SeedCortexM: base=0x" + Long.toHexString(base) + " size=" + size + " vector functions=" + nvec + " pointer-table functions=" + nptr);
    }
}
