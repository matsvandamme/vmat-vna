// Post-analysis dump: pseudocode of every function into one file, plus strings with their referrers.
import ghidra.app.script.GhidraScript;
import ghidra.app.decompiler.*;
import ghidra.program.model.address.*;
import ghidra.program.model.listing.*;
import ghidra.program.model.symbol.*;
import ghidra.program.model.data.StringDataInstance;
import java.io.*;

public class DumpAll extends GhidraScript {
    @Override
    public void run() throws Exception {
        String out = getScriptArgs()[0];
        DecompInterface ifc = new DecompInterface();
        ifc.openProgram(currentProgram);
        int n = 0, failed = 0;
        try (PrintWriter w = new PrintWriter(new FileWriter(out + ".c"))) {
            FunctionIterator it = currentProgram.getFunctionManager().getFunctions(true);
            while (it.hasNext()) {
                Function f = it.next();
                AddressSetView body = f.getBody();
                w.println("//==== // address: 0x" + Long.toHexString(f.getEntryPoint().getOffset()) + " // range: 0x"
                    + Long.toHexString(body.getMinAddress().getOffset()) + "-0x" + Long.toHexString(body.getMaxAddress().getOffset())
                    + " // name: " + f.getName());
                DecompileResults r = ifc.decompileFunction(f, 60, monitor);
                if (r != null && r.decompileCompleted()) { w.println(r.getDecompiledFunction().getC()); n++; }
                else { w.println("// DECOMPILE FAILED: " + (r == null ? "null" : r.getErrorMessage())); failed++; }
            }
        }
        int ns = 0;
        try (PrintWriter w = new PrintWriter(new FileWriter(out + ".strings.txt"))) {
            DataIterator di = currentProgram.getListing().getDefinedData(true);
            ReferenceManager rm = currentProgram.getReferenceManager();
            while (di.hasNext()) {
                Data d = di.next();
                if (!StringDataInstance.isString(d)) continue;
                StringBuilder refs = new StringBuilder();
                for (Reference ref : rm.getReferencesTo(d.getAddress())) {
                    Function f = getFunctionContaining(ref.getFromAddress());
                    refs.append(f == null ? "@" + ref.getFromAddress() : "FUN@" + f.getEntryPoint()).append(' ');
                }
                w.println(d.getAddress() + "\t" + d.getDefaultValueRepresentation() + "\t" + refs.toString().trim());
                ns++;
            }
        }
        println("DumpAll: functions=" + n + " failed=" + failed + " strings=" + ns + " -> " + out);
    }
}
