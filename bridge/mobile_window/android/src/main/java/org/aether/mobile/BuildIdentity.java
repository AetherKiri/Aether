package org.aether.mobile;

import android.app.Activity;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.os.Build;

import java.math.BigInteger;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.Locale;

/** Reports the current APK signer for the About screen. Never gates startup. */
public final class BuildIdentity {
    private BuildIdentity() {}

    @SuppressWarnings("deprecation")
    public static String signerSha256(Activity activity) {
        try {
            PackageManager manager = activity.getPackageManager();
            String id = activity.getPackageName();
            Signature[] signers;
            if (Build.VERSION.SDK_INT >= 28) {
                PackageInfo info = manager.getPackageInfo(id, PackageManager.GET_SIGNING_CERTIFICATES);
                if (info.signingInfo == null) return "";
                signers = info.signingInfo.getApkContentsSigners();
            } else {
                signers = manager.getPackageInfo(id, PackageManager.GET_SIGNATURES).signatures;
            }
            if (signers == null || signers.length != 1) return "";
            byte[] digest = MessageDigest.getInstance("SHA-256").digest(signers[0].toByteArray());
            return String.format(Locale.ROOT, "%064x", new BigInteger(1, digest));
        } catch (PackageManager.NameNotFoundException | NoSuchAlgorithmException | SecurityException e) {
            return "";
        }
    }
}
