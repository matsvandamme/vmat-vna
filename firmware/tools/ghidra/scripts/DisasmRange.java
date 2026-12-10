// Disassemble an address range that analysis did not reach (Thumb code) and print it.
//   analyzeHeadless PROJ_DIR NAME -process NAME -noanalysis -readOnly -scriptPath scripts \
//       -postScript DisasmRange.java OUT START(hex) END(hex)
import ghidra.app.script.GhidraScript;
import ghidra.app.cmd.disassemble.ArmDisassembleCommand;
import ghidra.program.model.address.*;
import ghidra.program.model.listing.*;
import ghidra.program.model.symbol.*;
import java.io.*;

public class DisasmRange extends GhidraScript {
    @Override
    public void run() throws Exception {
        String[] a = getScriptArgs();
        Address start = toAddr(Long.parseLong(a[1], 16));
        Address end = toAddr(Long.parseLong(a[2], 16));
        AddressSet set = new AddressSet(start, end);
        Listing listing = currentProgram.getListing();
        // Linear sweep: start a new disassembly wherever nothing is defined yet.
        for (Address p = start; p.compareTo(end) < 0; ) {
            if (listing.getInstructionAt(p) == null && listing.getDefinedDataAt(p) == null) {
                new ArmDisassembleCommand(p, new AddressSet(p, end), true).applyTo(currentProgram, monitor);
            }
            Instruction ins = listing.getInstructionAt(p);
            p = p.add(ins == null ? 2 : ins.getLength());
        }
        try (PrintWriter w = new PrintWriter(new FileWriter(a[0]))) {
            InstructionIterator ii = listing.getInstructions(set, true);
            while (ii.hasNext()) {
                Instruction ins = ii.next();
                StringBuilder line = new StringBuilder();
                line.append(Long.toHexString(ins.getAddress().getOffset())).append("  ").append(ins.toString());
                for (Reference ref : ins.getReferencesFrom()) {
                    Address to = ref.getToAddress();
                    if (ref.getReferenceType().isRead() && currentProgram.getMemory().contains(to)) {
                        try {
                            line.append("   ; [").append(to).append("]=0x")
                                .append(Integer.toHexString(currentProgram.getMemory().getInt(to)));
                        } catch (Exception e) { }
                    } else if (ref.getReferenceType().isCall() || ref.getReferenceType().isJump()) {
                        line.append("   ; -> ").append(to);
                    }
                }
                w.println(line);
            }
        }
        println("DisasmRange: " + start + " to " + end + " -> " + a[0]);
    }
}
