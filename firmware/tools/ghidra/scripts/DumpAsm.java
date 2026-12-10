// Post-analysis dump: the disassembly listing of every function into one file,
// with literal-pool loads resolved to their 32-bit value.
//   analyzeHeadless PROJ_DIR NAME -process NAME -noanalysis -scriptPath scripts -postScript DumpAsm.java OUT
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.*;
import ghidra.program.model.listing.*;
import ghidra.program.model.symbol.*;
import java.io.*;

public class DumpAsm extends GhidraScript {
    @Override
    public void run() throws Exception {
        String out = getScriptArgs()[0];
        int n = 0;
        try (PrintWriter w = new PrintWriter(new FileWriter(out + ".asm"))) {
            FunctionIterator it = currentProgram.getFunctionManager().getFunctions(true);
            Listing listing = currentProgram.getListing();
            while (it.hasNext()) {
                Function f = it.next();
                w.println("//==== // address: 0x" + Long.toHexString(f.getEntryPoint().getOffset()) + " // name: " + f.getName());
                InstructionIterator ii = listing.getInstructions(f.getBody(), true);
                while (ii.hasNext()) {
                    Instruction ins = ii.next();
                    StringBuilder line = new StringBuilder();
                    line.append(Long.toHexString(ins.getAddress().getOffset())).append("  ").append(ins.toString());
                    for (Reference ref : ins.getReferencesFrom()) {
                        Address to = ref.getToAddress();
                        if (ref.getReferenceType().isRead() && currentProgram.getMemory().contains(to)) {
                            try {
                                int v = currentProgram.getMemory().getInt(to);
                                line.append("   ; [").append(to).append("]=0x").append(Integer.toHexString(v));
                            } catch (Exception e) { }
                        } else if (ref.getReferenceType().isCall() || ref.getReferenceType().isJump()) {
                            line.append("   ; -> ").append(to);
                        }
                    }
                    w.println(line);
                    n++;
                }
            }
        }
        println("DumpAsm: instructions=" + n + " -> " + out + ".asm");
    }
}
