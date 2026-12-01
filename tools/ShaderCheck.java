// Offline compile checker for Photon RT.
//
// Emulates the parts of Iris' preprocessing that matter for compilation
// (#include resolution, option overrides, environment macros), then compiles
// every program with the real OpenGL driver through LWJGL and links vsh/fsh
// pairs so interface mismatches are caught too.
//
// Usage: java -cp <lwjgl jars> ShaderCheck.java <shaders dir> <world dir> [KEY=VALUE ...]
//   e.g. ShaderCheck.java shaders world0 COLORED_LIGHTS=true VOXY=define

import org.lwjgl.glfw.GLFW;
import org.lwjgl.opengl.GL;
import org.lwjgl.opengl.GL43;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.*;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

public class ShaderCheck {
    static final Pattern INCLUDE = Pattern.compile("^\\s*#include\\s+\"([^\"]+)\"");
    static final Pattern DEFINE = Pattern.compile("^(\\s*)(//)?\\s*#define\\s+(\\w+)(\\s+[^/]*?)?(\\s*//.*)?$");

    static Path root;
    static Map<String, String> overrides = new LinkedHashMap<>();
    static List<String> envDefines = new ArrayList<>();
    static List<Path> sourceFiles = new ArrayList<>();

    public static void main(String[] args) throws IOException {
        root = Path.of(args[0]).toAbsolutePath().normalize();
        String world = args[1];
        for (int i = 2; i < args.length; i++) {
            String[] kv = args[i].split("=", 2);
            if (kv[1].equals("define")) envDefines.add(kv[0]);
            else overrides.put(kv[0], kv[1]);
        }

        envDefines.addAll(List.of(
            "MC_VERSION 260300", "MC_GL_VERSION 460", "MC_GLSL_VERSION 460", "IS_IRIS",
            "IRIS_VERSION 11107", "MC_OS_WINDOWS", "MC_GL_VENDOR_NVIDIA", "MC_GL_RENDERER_GEFORCE",
            "MC_RENDER_QUALITY 1.0", "MC_SHADOW_QUALITY 1.0", "MC_HAND_DEPTH 0.125",
            "MC_RENDER_STAGE_NONE 0", "MC_RENDER_STAGE_SKY 1", "MC_RENDER_STAGE_SUNSET 2",
            "MC_RENDER_STAGE_CUSTOM_SKY 3", "MC_RENDER_STAGE_SUN 4", "MC_RENDER_STAGE_MOON 5",
            "MC_RENDER_STAGE_STARS 6", "MC_RENDER_STAGE_VOID 7", "MC_RENDER_STAGE_TERRAIN_SOLID 8",
            "MC_RENDER_STAGE_TERRAIN_CUTOUT_MIPPED 9", "MC_RENDER_STAGE_TERRAIN_CUTOUT 10",
            "MC_RENDER_STAGE_ENTITIES 11", "MC_RENDER_STAGE_BLOCK_ENTITIES 12",
            "MC_RENDER_STAGE_DESTROY 13", "MC_RENDER_STAGE_OUTLINE 14", "MC_RENDER_STAGE_DEBUG 15",
            "MC_RENDER_STAGE_HAND_SOLID 16", "MC_RENDER_STAGE_TERRAIN_TRANSLUCENT 17",
            "MC_RENDER_STAGE_TRIPWIRE 18", "MC_RENDER_STAGE_PARTICLES 19", "MC_RENDER_STAGE_CLOUDS 20",
            "MC_RENDER_STAGE_RAIN_SNOW 21", "MC_RENDER_STAGE_WORLD_BORDER 22",
            "MC_RENDER_STAGE_HAND_TRANSLUCENT 23"
        ));

        if (!GLFW.glfwInit()) throw new IllegalStateException("glfwInit failed");
        GLFW.glfwWindowHint(GLFW.GLFW_VISIBLE, GLFW.GLFW_FALSE);
        GLFW.glfwWindowHint(GLFW.GLFW_CONTEXT_VERSION_MAJOR, 4);
        GLFW.glfwWindowHint(GLFW.GLFW_CONTEXT_VERSION_MINOR, 6);
        GLFW.glfwWindowHint(GLFW.GLFW_OPENGL_PROFILE, GLFW.GLFW_OPENGL_COMPAT_PROFILE);
        long window = GLFW.glfwCreateWindow(64, 64, "shadercheck", 0, 0);
        if (window == 0) throw new IllegalStateException("window creation failed");
        GLFW.glfwMakeContextCurrent(window);
        GL.createCapabilities();
        System.out.println("GL: " + GL43.glGetString(GL43.GL_RENDERER) + " / " + GL43.glGetString(GL43.GL_VERSION));

        Path worldDir = root.resolve(world);
        Map<String, Map<String, Integer>> programs = new TreeMap<>();
        int failures = 0, total = 0;

        try (var stream = Files.list(worldDir)) {
            for (Path p : (Iterable<Path>) stream.sorted()::iterator) {
                String name = p.getFileName().toString();
                int dot = name.lastIndexOf('.');
                String base = name.substring(0, dot), ext = name.substring(dot + 1);
                int type = switch (ext) {
                    case "vsh" -> GL43.GL_VERTEX_SHADER;
                    case "fsh" -> GL43.GL_FRAGMENT_SHADER;
                    case "gsh" -> GL43.GL_GEOMETRY_SHADER;
                    case "csh" -> GL43.GL_COMPUTE_SHADER;
                    default -> -1;
                };
                if (type < 0) continue;
                // Programs whose uniforms/functions are injected by other mods
                // (Distant Horizons, Colorwheel, Photonics) or that are disabled
                // by default (DoF, TAAU) can't be checked standalone
                if (base.matches(System.getenv().getOrDefault(
                        "SKIP", "clrwl_.*|dh_.*|.*_voxels|composite2|composite3"))) continue;
                total++;
                int shader = compile(p, type);
                if (shader == 0) { failures++; continue; }
                programs.computeIfAbsent(base, k -> new LinkedHashMap<>()).put(ext, shader);
            }
        }

        // Link vertex/fragment pairs to catch interface mismatches
        for (var entry : programs.entrySet()) {
            var stages = entry.getValue();
            if (!stages.containsKey("vsh") || !stages.containsKey("fsh")) continue;
            int prog = GL43.glCreateProgram();
            for (int s : stages.values()) GL43.glAttachShader(prog, s);
            GL43.glLinkProgram(prog);
            if (GL43.glGetProgrami(prog, GL43.GL_LINK_STATUS) == 0) {
                failures++;
                System.out.println("LINK FAIL " + world + "/" + entry.getKey());
                System.out.println(indent(GL43.glGetProgramInfoLog(prog)));
            }
        }

        System.out.println(world + ": " + (total) + " stages, " + failures + " failures");
        GLFW.glfwTerminate();
        System.exit(failures == 0 ? 0 : 1);
    }

    static int compile(Path file, int type) throws IOException {
        sourceFiles.clear();
        StringBuilder out = new StringBuilder();
        List<String> lines = Files.readAllLines(file);
        // Iris places the #version directive first; environment defines follow it
        int versionLine = -1;
        for (int i = 0; i < lines.size(); i++) {
            if (lines.get(i).trim().startsWith("#version")) { versionLine = i; break; }
        }
        out.append(lines.get(versionLine)).append('\n');
        for (String d : envDefines) out.append("#define ").append(d).append('\n');
        sourceFiles.add(file);
        out.append("#line ").append(versionLine + 2).append(" 0\n");
        for (int i = versionLine + 1; i < lines.size(); i++) {
            appendLine(out, lines.get(i), file, 0, i + 1, new HashSet<>());
        }

        int shader = GL43.glCreateShader(type);
        GL43.glShaderSource(shader, out);
        GL43.glCompileShader(shader);
        String log = GL43.glGetShaderInfoLog(shader);
        boolean ok = GL43.glGetShaderi(shader, GL43.GL_COMPILE_STATUS) != 0;
        String rel = root.relativize(file).toString().replace('\\', '/');
        if (!ok) {
            System.out.println("FAIL " + rel);
            System.out.println(indent(mapLog(log)));
            return 0;
        }
        if (log != null && log.toLowerCase().contains("warning") && System.getenv("SHOW_WARNINGS") != null) {
            System.out.println("WARN " + rel);
            System.out.println(indent(mapLog(log)));
        }
        return shader;
    }

    static void appendLine(StringBuilder out, String line, Path file, int fileIndex, int lineNo, Set<Path> stack) throws IOException {
        Matcher inc = INCLUDE.matcher(line);
        if (inc.find()) {
            String target = inc.group(1);
            Path resolved = target.startsWith("/")
                ? root.resolve(target.substring(1))
                : file.getParent().resolve(target);
            resolved = resolved.normalize();
            if (!Files.exists(resolved)) {
                // Missing include inside a disabled branch is fine for Iris too; let the driver decide
                out.append("// missing include ").append(target).append('\n');
                return;
            }
            int idx = sourceFiles.size();
            sourceFiles.add(resolved);
            out.append("#line 1 ").append(idx).append('\n');
            List<String> incLines = Files.readAllLines(resolved);
            for (int i = 0; i < incLines.size(); i++) {
                appendLine(out, incLines.get(i), resolved, idx, i + 1, stack);
            }
            out.append("#line ").append(lineNo + 1).append(' ').append(fileIndex).append('\n');
            return;
        }
        Matcher def = DEFINE.matcher(line);
        if (def.matches() && overrides.containsKey(def.group(3))) {
            String name = def.group(3), value = overrides.get(name);
            if (value.equals("true")) line = "#define " + name;
            else if (value.equals("false")) line = "//#define " + name;
            else line = "#define " + name + " " + value;
        }
        out.append(line).append('\n');
    }

    static final Pattern NV_LOC = Pattern.compile("(\\d+)\\((\\d+)\\)");

    static String mapLog(String log) {
        Matcher m = NV_LOC.matcher(log);
        StringBuilder sb = new StringBuilder();
        while (m.find()) {
            int idx = Integer.parseInt(m.group(1));
            String name = idx < sourceFiles.size()
                ? root.relativize(sourceFiles.get(idx)).toString().replace('\\', '/')
                : "?" + idx;
            m.appendReplacement(sb, Matcher.quoteReplacement(name + ":" + m.group(2)));
        }
        m.appendTail(sb);
        return sb.toString();
    }

    static String indent(String s) {
        return s == null ? "" : "    " + s.strip().replace("\n", "\n    ");
    }
}
