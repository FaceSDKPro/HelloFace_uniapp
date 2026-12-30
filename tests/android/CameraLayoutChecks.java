import uts.sdk.modules.HelloFaceVerify.HelloFaceVerifyCameraLayout;

/** Exercises the native layout in pixels after system bars and cutouts are excluded. */
public final class CameraLayoutChecks {
    private static void check(boolean condition, String message) {
        if (!condition) throw new AssertionError(message);
    }

    public static void main(String[] args) {
        // Huawei GRA-UL00: 1080 × 1920, 72 px status bar and 108 px navigation bar.
        HelloFaceVerifyCameraLayout huawei = new HelloFaceVerifyCameraLayout(1080, 1740, 3f, true);
        check(huawei.getDiameter() == 907, "Use the full width-based circle on a 580 dp screen");
        check(huawei.getTitleTop() < 119 * 3 && huawei.getCircleTop() < 160 * 3 &&
                huawei.getTipsTop() < 508 * 3, "Move all prompts and the circle above their old positions");

        for (float density : new float[]{1f, 1.5f, 2.625f, 3f, 4f}) {
            for (int width : new int[]{320, 360, 412}) {
                int lastSize = 0;
                for (int height = 420; height <= 960; height++) {
                    int w = Math.round(width * density), h = Math.round(height * density);
                    HelloFaceVerifyCameraLayout ui = new HelloFaceVerifyCameraLayout(w, h, density, true);
                    HelloFaceVerifyCameraLayout silent = new HelloFaceVerifyCameraLayout(w, h, density, false);
                    check(ui.getTitleTop() >= Math.round(56 * density), "Keep the navigation bar clear");
                    check(ui.getCircleTop() >= ui.getTitleTop() + Math.round(34 * density), "Title overlaps ring");
                    check(ui.getDiameter() >= lastSize && ui.getDiameter() <= w, "Circle shrinks or overflows");
                    int gap = Math.round(16 * density);
                    check(silent.getDiameter() == ui.getDiameter() && silent.getCircleTop() == ui.getCircleTop(), "Ring moved between modes");
                    check(silent.getTipsTop() == ui.getCircleTop() + ui.getDiameter() + gap, "Silent mode left an empty action row");
                    check(ui.getPhaseTop() == silent.getTipsTop(), "Countdown should sit next to ring");
                    check(ui.getTipsTop() == ui.getPhaseTop() + Math.round(26 * density) + gap, "Always reserve the action row in action mode");
                    check(ui.getTipsTop() + Math.round(48 * density) <= h - Math.round(24 * density), "Tips clipped");
                    lastSize = ui.getDiameter();
                }
            }
        }
        HelloFaceVerifyCameraLayout tall = new HelloFaceVerifyCameraLayout(360, 900, 1f, false);
        check(tall.getTitleTop() == 80 && tall.getDiameter() == 302, "Anchor to header on tall screens");
        System.out.println("PASS Android camera layout: Huawei, short and tall screens");
    }
}
