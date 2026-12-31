package org.aether.unity;

/** Size an IL2CPP player in the available Android window, in physical pixels. */
final class UnityViewport {
    final int width, height;

    private UnityViewport(int width, int height) {
        this.width = width;
        this.height = height;
    }

    static double aspect(double imported) {
        return imported >= 0.2 && imported <= 5.0 ? imported : 16.0 / 9.0;
    }

    static UnityViewport fit(int width, int height, double imported) {
        if (width <= 0 || height <= 0) return new UnityViewport(0, 0);
        double ratio = aspect(imported);
        if (width > height * ratio)
            width = Math.max(1, (int)Math.round(height * ratio));
        else
            height = Math.max(1, (int)Math.round(width / ratio));
        return new UnityViewport(width, height);
    }
}
