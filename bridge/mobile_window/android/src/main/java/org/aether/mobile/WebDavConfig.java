package org.aether.mobile;

import android.content.Context;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.AtomicFile;
import java.io.File;
import java.io.FileOutputStream;
import java.security.KeyStore;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** A single authenticated record encrypted by an Android Keystore key. */
public final class WebDavConfig {
    private static final String ALIAS = "aether.webdav.v1";
    private static final String PROVIDER = "AndroidKeyStore";
    private static final int IV_BYTES = 12;
    private static final int TAG_BITS = 128;
    private static final byte[] EMPTY = new byte[0];

    private WebDavConfig() {}

    // Called only by JNI. Null input reads, empty input clears. Null output
    // indicates an error, empty output a missing record or successful write.
    private static synchronized byte[] access(Context context, byte[] json) {
        try {
            AtomicFile file = new AtomicFile(new File(context.getNoBackupFilesDir(), ALIAS));
            KeyStore store = KeyStore.getInstance(PROVIDER);
            store.load(null);
            if (json != null && json.length == 0) {
                file.delete();
                if (store.containsAlias(ALIAS)) store.deleteEntry(ALIAS);
                return file.getBaseFile().exists() ? null : EMPTY;
            }
            SecretKey key = (SecretKey) store.getKey(ALIAS, null);
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            if (json == null) {
                if (!file.getBaseFile().exists()) return EMPTY;
                byte[] data = file.readFully();
                if (key == null || data.length < IV_BYTES + TAG_BITS / 8) return null;
                cipher.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(TAG_BITS, data, 0, IV_BYTES));
                return cipher.doFinal(data, IV_BYTES, data.length - IV_BYTES);
            }
            if (key == null) {
                KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, PROVIDER);
                generator.init(new KeyGenParameterSpec.Builder(ALIAS,
                    KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256).build());
                key = generator.generateKey();
            }
            cipher.init(Cipher.ENCRYPT_MODE, key);
            byte[] iv = cipher.getIV();
            if (iv.length != IV_BYTES) return null;
            byte[] encrypted = cipher.doFinal(json);
            byte[] data = Arrays.copyOf(iv, IV_BYTES + encrypted.length);
            System.arraycopy(encrypted, 0, data, IV_BYTES, encrypted.length);
            FileOutputStream output = file.startWrite();
            try {
                output.write(data);
                file.finishWrite(output);
            } catch (Exception failure) {
                file.failWrite(output);
                return null;
            }
            return Arrays.equals(data, file.readFully()) ? EMPTY : null;
        } catch (Exception ignored) {
            return null;
        }
    }
}
