package studio.jiayu.minitoo.stereopair;

/** Match only the exact address exposed by a system A2DP route. Names can be identical. */
final class OutputChoice {
    private OutputChoice() {}

    static boolean matches(String routeId, String address) {
        if (address == null || address.length() != 17 || routeId == null) return false;
        int start = routeId.length() - address.length();
        return start > 0 && routeId.charAt(start - 1) == ':'
                && routeId.regionMatches(true, start, address, 0, address.length());
    }
}
