package studio.jiayu.minitoo.stereopair;

import java.util.Locale;

/** Only Bluetooth addresses are persisted, never a changing discovery index. */
final class PairSelection {
    private final String[] assignment = new String[2];

    PairSelection(String left, String right) {
        assignment[0] = canonical(left);
        assignment[1] = canonical(right);
        if (assignment[0] != null && assignment[0].equals(assignment[1])) assignment[1] = null;
    }
    static String canonical(String raw) {
        if (raw == null) return null;
        String address = raw.replace('-', ':').toUpperCase(Locale.ROOT);
        return address.matches("([0-9A-F]{2}:){5}[0-9A-F]{2}") ? address : null;
    }
    static boolean isMiniToo(String name) {
        return name != null && name.toLowerCase(Locale.ROOT).replaceAll("[^a-z0-9]", "").contains("minitoo");
    }
    static String suffix(String address) {
        return address == null ? "" : address.substring(9);
    }
    String get(int side) { return assignment[side]; }
    int sideOf(String address) {
        if (address == null) return -1;
        return address.equals(assignment[0]) ? 0 : address.equals(assignment[1]) ? 1 : -1;
    }
    boolean complete() { return assignment[0] != null && assignment[1] != null; }
    void assign(int side, String address) {
        String next = canonical(address);
        if (address != null && next == null) throw new IllegalArgumentException("蓝牙地址无效");
        if (next != null && next.equals(assignment[1-side])) assignment[1-side] = assignment[side];
        assignment[side] = next;
    }
    void swap() {
        String old = assignment[0];
        assignment[0] = assignment[1];
        assignment[1] = old;
    }
}
