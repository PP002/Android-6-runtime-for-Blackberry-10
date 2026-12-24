// Readable Java equivalent of src/smali/android/media/NdImageReaderGl.smali
// (the exact compiled bytecode included in framework-newdroid23-full.jar).
package android.media;

import android.graphics.SurfaceTexture;
import android.hardware.Camera;
import android.opengl.EGL14;
import android.opengl.EGLConfig;
import android.opengl.EGLContext;
import android.opengl.EGLDisplay;
import android.opengl.EGLSurface;
import android.opengl.GLES20;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.SystemClock;
import android.util.Log;
import android.view.Surface;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

final class NdImageReaderGl
        implements SurfaceTexture.OnFrameAvailableListener, Runnable {
    private static final String TAG = "NdImageReaderGL";

    private int aPos;
    private int aUv;
    private volatile boolean closed;
    private Object[] copyPoolSlot;
    private EGLContext ctx;
    private EGLDisplay dpy;
    private final int format;
    private int frameCount;
    private final int h;
    private Handler handler;
    private final CountDownLatch initLatch;
    private long lastFrameMs;
    private int latchedVoipMode;
    private int oesTex;
    private EGLSurface pbuf;
    private ByteBuffer[] pool;
    private int poolIdx;
    private FloatBuffer posBuf;
    private int prog;
    private final ImageReader reader;
    private volatile int runMode;
    SurfaceTexture st;
    Surface surface;
    private final float[] texMat;
    private HandlerThread thread;
    private int uTex;
    private int uTexMat;
    private FloatBuffer uvBuf180;
    private FloatBuffer uvBufNormal;
    private final int w;

    NdImageReaderGl(ImageReader reader, int w, int h, int format) {
        this.reader = reader;
        this.w = w;
        this.h = h;
        this.format = format;
        this.texMat = new float[16];
        this.initLatch = new CountDownLatch(1);
    }

    private static int compileShader(int type, String src) {
        int shader = GLES20.glCreateShader(type);
        if (shader == 0) {
            return 0;
        }
        GLES20.glShaderSource(shader, src);
        GLES20.glCompileShader(shader);
        int[] status = new int[1];
        GLES20.glGetShaderiv(shader, GLES20.GL_COMPILE_STATUS, status, 0);
        if (status[0] == 0) {
            Log.e(TAG, "shader compile failed type=" + type + ": "
                    + GLES20.glGetShaderInfoLog(shader));
            GLES20.glDeleteShader(shader);
            return 0;
        }
        return shader;
    }

    private static void deleteOneTex(int[] textures, int offset) {
        GLES20.glDeleteTextures(1, textures, offset);
    }

    private void initGl() {
        try {
            dpy = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY);
            if (dpy == null || dpy.equals(EGL14.EGL_NO_DISPLAY)) {
                Log.e(TAG, "eglGetDisplay failed");
                return;
            }
            int[] ver = new int[2];
            if (!EGL14.eglInitialize(dpy, ver, 0, ver, 1)) {
                Log.e(TAG, "eglInitialize failed");
                return;
            }

            int[] configAttribs = {
                EGL14.EGL_SURFACE_TYPE, EGL14.EGL_PBUFFER_BIT,
                EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT,
                EGL14.EGL_RED_SIZE, 8,
                EGL14.EGL_GREEN_SIZE, 8,
                EGL14.EGL_BLUE_SIZE, 8,
                EGL14.EGL_ALPHA_SIZE, 8,
                EGL14.EGL_NONE
            };
            EGLConfig[] configs = new EGLConfig[1];
            int[] numConfigs = new int[1];
            if (!EGL14.eglChooseConfig(dpy, configAttribs, 0, configs, 0, 1, numConfigs, 0)
                    || numConfigs[0] <= 0 || configs[0] == null) {
                Log.e(TAG, "eglChooseConfig failed");
                return;
            }
            EGLConfig config = configs[0];

            int[] ctxAttribs = {
                EGL14.EGL_CONTEXT_CLIENT_VERSION, 2,
                EGL14.EGL_NONE
            };
            ctx = EGL14.eglCreateContext(dpy, config, EGL14.EGL_NO_CONTEXT, ctxAttribs, 0);
            if (ctx == null || ctx.equals(EGL14.EGL_NO_CONTEXT)) {
                Log.e(TAG, "eglCreateContext failed");
                return;
            }

            int[] pbufAttribs = {
                EGL14.EGL_WIDTH, w,
                EGL14.EGL_HEIGHT, h,
                EGL14.EGL_NONE
            };
            pbuf = EGL14.eglCreatePbufferSurface(dpy, config, pbufAttribs, 0);
            if (pbuf == null || pbuf.equals(EGL14.EGL_NO_SURFACE)) {
                Log.e(TAG, "eglCreatePbufferSurface failed");
                return;
            }

            if (!EGL14.eglMakeCurrent(dpy, pbuf, pbuf, ctx)) {
                Log.e(TAG, "eglMakeCurrent failed");
                return;
            }

            int[] texIds = new int[1];
            GLES20.glGenTextures(1, texIds, 0);
            oesTex = texIds[0];
            int GL_TEXTURE_EXTERNAL_OES = 0x8d65;
            GLES20.glBindTexture(GL_TEXTURE_EXTERNAL_OES, oesTex);
            GLES20.glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER,
                    GLES20.GL_LINEAR);
            GLES20.glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER,
                    GLES20.GL_LINEAR);
            GLES20.glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S,
                    GLES20.GL_CLAMP_TO_EDGE);
            GLES20.glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T,
                    GLES20.GL_CLAMP_TO_EDGE);

            int vs = compileShader(GLES20.GL_VERTEX_SHADER,
                    "attribute vec2 aPos;\n"
                    + "attribute vec2 aUv;\n"
                    + "uniform mat4 uTexMat;\n"
                    + "varying vec2 vUv;\n"
                    + "void main() {\n"
                    + "  gl_Position = vec4(aPos, 0.0, 1.0);\n"
                    + "  vUv = (uTexMat * vec4(aUv, 0.0, 1.0)).xy;\n"
                    + "}\n");
            if (vs == 0) {
                return;
            }
            int fs = compileShader(GLES20.GL_FRAGMENT_SHADER,
                    "#extension GL_OES_EGL_image_external : require\n"
                    + "precision mediump float;\n"
                    + "uniform samplerExternalOES uTex;\n"
                    + "varying vec2 vUv;\n"
                    + "void main() {\n"
                    + "  gl_FragColor = texture2D(uTex, vUv);\n"
                    + "}\n");
            if (fs == 0) {
                GLES20.glDeleteShader(vs);
                return;
            }
            int program = GLES20.glCreateProgram();
            if (program == 0) {
                GLES20.glDeleteShader(vs);
                GLES20.glDeleteShader(fs);
                return;
            }
            GLES20.glAttachShader(program, vs);
            GLES20.glAttachShader(program, fs);
            GLES20.glLinkProgram(program);
            GLES20.glDeleteShader(vs);
            GLES20.glDeleteShader(fs);

            int[] linkStatus = new int[1];
            GLES20.glGetProgramiv(program, GLES20.GL_LINK_STATUS, linkStatus, 0);
            if (linkStatus[0] == 0) {
                Log.e(TAG, "program link failed: " + GLES20.glGetProgramInfoLog(program));
                GLES20.glDeleteProgram(program);
                return;
            }

            prog = program;
            aPos = GLES20.glGetAttribLocation(program, "aPos");
            aUv = GLES20.glGetAttribLocation(program, "aUv");
            uTexMat = GLES20.glGetUniformLocation(program, "uTexMat");
            uTex = GLES20.glGetUniformLocation(program, "uTex");

            posBuf = makeFloatBuf(new float[] {
                -1.0f, -1.0f,
                 1.0f, -1.0f,
                -1.0f,  1.0f,
                 1.0f,  1.0f
            });
            uvBufNormal = makeFloatBuf(new float[] {
                0.0f, 1.0f,
                1.0f, 1.0f,
                0.0f, 0.0f,
                1.0f, 0.0f
            });
            uvBuf180 = makeFloatBuf(new float[] {
                1.0f, 0.0f,
                0.0f, 0.0f,
                1.0f, 1.0f,
                0.0f, 1.0f
            });

            int byteSize = w * h * 4;
            ByteBuffer[] readbackPool = new ByteBuffer[2];
            for (int i = 0; i < 2; i++) {
                readbackPool[i] = ByteBuffer.allocateDirect(byteSize);
            }
            pool = readbackPool;

            ByteBuffer[] copyBufs = new ByteBuffer[2];
            for (int i = 0; i < 2; i++) {
                copyBufs[i] = ByteBuffer.allocateDirect(byteSize);
            }
            copyPoolSlot = new Object[] { copyBufs, new int[2] };

            SurfaceTexture texture = new SurfaceTexture(oesTex);
            texture.setDefaultBufferSize(w, h);
            texture.setOnFrameAvailableListener(this);
            st = texture;
            surface = new Surface(texture);

            Log.i(TAG, "init ok " + w + "x" + h + " fmt=" + format
                    + " tex=" + oesTex + " prog=" + prog);
        } catch (Throwable t) {
            Log.e(TAG, "initGl exception", t);
        }
    }

    private static FloatBuffer makeFloatBuf(float[] data) {
        FloatBuffer fb = ByteBuffer.allocateDirect(data.length * 4)
                .order(ByteOrder.nativeOrder())
                .asFloatBuffer();
        fb.put(data);
        fb.position(0);
        return fb;
    }

    private void releaseGl() {
        try {
            if (surface != null) {
                surface.release();
                surface = null;
            }
        } catch (Throwable ignored) {
        }
        try {
            if (st != null) {
                st.setOnFrameAvailableListener(null);
                st.release();
                st = null;
            }
        } catch (Throwable ignored) {
        }
        if (dpy != null && ctx != null) {
            try {
                if (pbuf != null) {
                    EGL14.eglMakeCurrent(dpy, pbuf, pbuf, ctx);
                }
                if (prog != 0) {
                    GLES20.glDeleteProgram(prog);
                    prog = 0;
                }
                if (oesTex != 0) {
                    deleteOneTex(new int[] { oesTex }, 0);
                    oesTex = 0;
                }
            } catch (Throwable ignored) {
            }
            try {
                EGL14.eglMakeCurrent(dpy, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE,
                        EGL14.EGL_NO_CONTEXT);
            } catch (Throwable ignored) {
            }
            try {
                if (pbuf != null) {
                    EGL14.eglDestroySurface(dpy, pbuf);
                    pbuf = null;
                }
            } catch (Throwable ignored) {
            }
            try {
                if (ctx != null) {
                    EGL14.eglDestroyContext(dpy, ctx);
                    ctx = null;
                }
            } catch (Throwable ignored) {
            }
            try {
                EGL14.eglReleaseThread();
            } catch (Throwable ignored) {
            }
            dpy = null;
        }
        pool = null;
        copyPoolSlot = null;
        try {
            if (thread != null) {
                thread.quit();
                thread = null;
            }
        } catch (Throwable ignored) {
        }
    }

    void close() {
        if (closed) {
            return;
        }
        closed = true;
        if (handler != null) {
            runMode = 1;
            handler.post(this);
        }
    }

    @Override
    public void onFrameAvailable(SurfaceTexture unused) {
        if (closed || reader.ndIsClosed()) {
            return;
        }
        if (dpy == null || ctx == null || pbuf == null || st == null) {
            return;
        }
        try {
            EGL14.eglMakeCurrent(dpy, pbuf, pbuf, ctx);
            st.updateTexImage();
            if (!reader.ndHasListener()) {
                return;
            }
            long nowMs = SystemClock.uptimeMillis();
            if (nowMs - lastFrameMs < 60L) {
                return;
            }
            lastFrameMs = nowMs;

            st.getTransformMatrix(texMat);
            GLES20.glViewport(0, 0, w, h);
            GLES20.glUseProgram(prog);
            GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
            GLES20.glBindTexture(0x8d65, oesTex);
            GLES20.glUniform1i(uTex, 0);
            GLES20.glUniformMatrix4fv(uTexMat, 1, false, texMat, 0);

            posBuf.position(0);
            GLES20.glEnableVertexAttribArray(aPos);
            GLES20.glVertexAttribPointer(aPos, 2, GLES20.GL_FLOAT, false, 0, posBuf);

            // Latch non-zero VoIP camera mode so a stale Camera.release() during audio
            // toggles (mic/speaker) cannot reset the active stream's orientation.
            int mode = Camera.ndWeChatVoipMode;
            if (mode > 0) {
                latchedVoipMode = mode;
            } else {
                mode = latchedVoipMode;
            }
            FloatBuffer uv = (mode == 2) ? uvBuf180 : uvBufNormal;
            uv.position(0);
            GLES20.glEnableVertexAttribArray(aUv);
            GLES20.glVertexAttribPointer(aUv, 2, GLES20.GL_FLOAT, false, 0, uv);

            GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4);

            ByteBuffer[] readbackPool = pool;
            if (readbackPool == null) {
                return;
            }
            ByteBuffer buf = readbackPool[poolIdx];
            poolIdx = (poolIdx + 1) % readbackPool.length;
            buf.clear();

            GLES20.glPixelStorei(GLES20.GL_PACK_ALIGNMENT, 4);
            GLES20.glReadPixels(0, 0, w, h, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, buf);
            frameCount++;

            ByteBuffer dup = buf.duplicate();
            dup.position(0);
            dup.limit(w * h * 4);
            Image.Plane plane = Image.Plane.ndCreate(dup, w * 4, 4);
            Image image = Image.ndCreate(w, h, format, st.getTimestamp(),
                    new Image.Plane[] { plane });

            Object[] slot = copyPoolSlot;
            if (slot != null) {
                try {
                    ByteBuffer.ndEnterPool(slot);
                    reader.ndDeliver(image);
                } catch (Throwable t) {
                    Log.e(TAG, "onFrameAvailable exception", t);
                    return;
                } finally {
                    ByteBuffer.ndExitPool(slot);
                }
            } else {
                reader.ndDeliver(image);
            }

            if (frameCount == 1 || frameCount % 150 == 0) {
                long elapsedMs = SystemClock.uptimeMillis() - nowMs;
                Log.i(TAG, "frame #" + frameCount + " " + w + "x" + h
                        + " mode=" + latchedVoipMode
                        + " m5=" + texMat[5]
                        + " m13=" + texMat[13]
                        + " ms=" + elapsedMs);
            }
        } catch (Throwable t) {
            Log.e(TAG, "onFrameAvailable exception", t);
        }
    }

    @Override
    public void run() {
        if (runMode == 0) {
            try {
                initGl();
            } finally {
                initLatch.countDown();
            }
            return;
        }
        releaseGl();
    }

    Surface start() {
        HandlerThread ht = new HandlerThread(TAG);
        thread = ht;
        ht.start();
        handler = new Handler(ht.getLooper());
        runMode = 0;
        handler.post(this);
        try {
            initLatch.await(5L, TimeUnit.SECONDS);
        } catch (InterruptedException ignored) {
        }
        if (surface == null) {
            close();
            return null;
        }
        return surface;
    }
}
