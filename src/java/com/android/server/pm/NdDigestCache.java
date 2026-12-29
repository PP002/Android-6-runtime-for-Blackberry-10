package com.android.server.pm;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.InputStreamReader;
import java.security.MessageDigest;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Persistent and in-memory APK SHA-1 digest cache keyed by path, file size,
 * and last-modified timestamp. Avoids re-reading large APKs on every app launch.
 */
public final class NdDigestCache {
    private static final ConcurrentHashMap<String, byte[]> MEM =
            new ConcurrentHashMap<String, byte[]>();
    private static final String CACHE_DIR = "/data/system/nd-digest-cache";
    private static final char[] HEX = "0123456789abcdef".toCharArray();

    private NdDigestCache() {
    }

    private static String statTag(String path) {
        if (path == null) {
            return null;
        }
        File f = new File(path);
        long len = f.length();
        long mod = f.lastModified();
        if (len <= 0L || mod <= 0L) {
            return null;
        }
        return len + ":" + mod;
    }

    private static String toHex(byte[] data) {
        char[] out = new char[data.length * 2];
        for (int i = 0; i < data.length; i++) {
            int v = data[i] & 0xff;
            out[i * 2] = HEX[v >>> 4];
            out[i * 2 + 1] = HEX[v & 0x0f];
        }
        return new String(out);
    }

    private static byte[] fromHex(String hex) {
        if (hex == null) {
            return null;
        }
        int n = hex.length();
        if (n < 32 || (n & 1) != 0) {
            return null;
        }
        byte[] out = new byte[n / 2];
        for (int i = 0; i < n; i += 2) {
            int hi = Character.digit(hex.charAt(i), 16);
            int lo = Character.digit(hex.charAt(i + 1), 16);
            if (hi < 0 || lo < 0) {
                return null;
            }
            out[i / 2] = (byte) ((hi << 4) | lo);
        }
        return out;
    }

    private static File cacheFileFor(String path) throws Exception {
        MessageDigest md = MessageDigest.getInstance("SHA-1");
        byte[] h = md.digest(path.getBytes("UTF-8"));
        return new File(CACHE_DIR, toHex(h) + ".txt");
    }

    public static byte[] get(String srcFile) {
        try {
            String tag = statTag(srcFile);
            if (tag == null) {
                return null;
            }
            String memKey = srcFile + "|" + tag;
            byte[] hit = MEM.get(memKey);
            if (hit != null) {
                return hit.clone();
            }
            File cf = cacheFileFor(srcFile);
            if (!cf.isFile()) {
                return null;
            }
            BufferedReader br = null;
            try {
                br = new BufferedReader(new InputStreamReader(new FileInputStream(cf), "UTF-8"));
                String l1 = br.readLine();
                String l2 = br.readLine();
                String l3 = br.readLine();
                if (!srcFile.equals(l1) || !tag.equals(l2)) {
                    return null;
                }
                byte[] raw = fromHex(l3);
                if (raw == null) {
                    return null;
                }
                MEM.put(memKey, raw.clone());
                return raw;
            } finally {
                if (br != null) {
                    try {
                        br.close();
                    } catch (Throwable ignored) {
                    }
                }
            }
        } catch (Throwable t) {
            return null;
        }
    }

    public static void put(String srcFile, byte[] digest) {
        try {
            if (srcFile == null || digest == null || digest.length == 0) {
                return;
            }
            String tag = statTag(srcFile);
            if (tag == null) {
                return;
            }
            MEM.put(srcFile + "|" + tag, digest.clone());
            File dir = new File(CACHE_DIR);
            if (!dir.isDirectory()) {
                dir.mkdirs();
            }
            File cf = cacheFileFor(srcFile);
            File tmp = new File(dir, cf.getName() + ".tmp");
            String body = srcFile + "\n" + tag + "\n" + toHex(digest) + "\n";
            FileOutputStream fos = null;
            try {
                fos = new FileOutputStream(tmp);
                fos.write(body.getBytes("UTF-8"));
                fos.flush();
            } finally {
                if (fos != null) {
                    try {
                        fos.close();
                    } catch (Throwable ignored) {
                    }
                }
            }
            tmp.renameTo(cf);
        } catch (Throwable ignored) {
        }
    }
}
