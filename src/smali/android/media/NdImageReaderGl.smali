.class final Landroid/media/NdImageReaderGl;
.super Ljava/lang/Object;
.source "NdImageReaderGl.java"

# interfaces
.implements Landroid/graphics/SurfaceTexture$OnFrameAvailableListener;
.implements Ljava/lang/Runnable;


# static fields
.field private static final TAG:Ljava/lang/String; = "NdImageReaderGL"


# instance fields
.field private aPos:I

.field private aUv:I

.field private volatile closed:Z

.field private copyPoolSlot:[Ljava/lang/Object;

.field private ctx:Landroid/opengl/EGLContext;

.field private dpy:Landroid/opengl/EGLDisplay;

.field private final format:I

.field private frameCount:I

.field private final h:I

.field private handler:Landroid/os/Handler;

.field private final initLatch:Ljava/util/concurrent/CountDownLatch;

.field private lastFrameMs:J

.field private latchedVoipMode:I

.field private oesTex:I

.field private pbuf:Landroid/opengl/EGLSurface;

.field private pool:[Ljava/nio/ByteBuffer;

.field private poolIdx:I

.field private posBuf:Ljava/nio/FloatBuffer;

.field private prog:I

.field private final reader:Landroid/media/ImageReader;

.field private volatile runMode:I

.field st:Landroid/graphics/SurfaceTexture;

.field surface:Landroid/view/Surface;

.field private final texMat:[F

.field private thread:Landroid/os/HandlerThread;

.field private uTex:I

.field private uTexMat:I

.field private uvBuf180:Ljava/nio/FloatBuffer;

.field private uvBufNormal:Ljava/nio/FloatBuffer;

.field private final w:I


# direct methods
.method constructor <init>(Landroid/media/ImageReader;III)V
    .registers 6

    invoke-direct {p0}, Ljava/lang/Object;-><init>()V

    iput-object p1, p0, Landroid/media/NdImageReaderGl;->reader:Landroid/media/ImageReader;

    iput p2, p0, Landroid/media/NdImageReaderGl;->w:I

    iput p3, p0, Landroid/media/NdImageReaderGl;->h:I

    iput p4, p0, Landroid/media/NdImageReaderGl;->format:I

    const/16 p1, 0x10

    new-array p1, p1, [F

    iput-object p1, p0, Landroid/media/NdImageReaderGl;->texMat:[F

    new-instance p1, Ljava/util/concurrent/CountDownLatch;

    const/4 v0, 0x1

    invoke-direct {p1, v0}, Ljava/util/concurrent/CountDownLatch;-><init>(I)V

    iput-object p1, p0, Landroid/media/NdImageReaderGl;->initLatch:Ljava/util/concurrent/CountDownLatch;

    return-void
.end method

.method private static compileShader(ILjava/lang/String;)I
    .registers 6

    invoke-static {p0}, Landroid/opengl/GLES20;->glCreateShader(I)I

    move-result v0

    const/4 v1, 0x0

    if-nez v0, :cond_8

    return v1

    :cond_8
    invoke-static {v0, p1}, Landroid/opengl/GLES20;->glShaderSource(ILjava/lang/String;)V

    invoke-static {v0}, Landroid/opengl/GLES20;->glCompileShader(I)V

    const/4 v2, 0x1

    new-array v2, v2, [I

    const v3, 0x8b81

    invoke-static {v0, v3, v2, v1}, Landroid/opengl/GLES20;->glGetShaderiv(II[II)V

    aget v2, v2, v1

    if-nez v2, :cond_41

    new-instance v2, Ljava/lang/StringBuilder;

    invoke-direct {v2}, Ljava/lang/StringBuilder;-><init>()V

    const-string v3, "shader compile failed type="

    invoke-virtual {v2, v3}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    invoke-virtual {v2, p0}, Ljava/lang/StringBuilder;->append(I)Ljava/lang/StringBuilder;

    const-string v3, ": "

    invoke-virtual {v2, v3}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    invoke-static {v0}, Landroid/opengl/GLES20;->glGetShaderInfoLog(I)Ljava/lang/String;

    move-result-object v3

    invoke-virtual {v2, v3}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    const-string v3, "NdImageReaderGL"

    invoke-virtual {v2}, Ljava/lang/StringBuilder;->toString()Ljava/lang/String;

    move-result-object v2

    invoke-static {v3, v2}, Landroid/util/Log;->e(Ljava/lang/String;Ljava/lang/String;)I

    invoke-static {v0}, Landroid/opengl/GLES20;->glDeleteShader(I)V

    return v1

    :cond_41
    return v0
.end method

.method private static deleteOneTex([II)V
    .registers 3

    const/4 v0, 0x1

    invoke-static {v0, p0, p1}, Landroid/opengl/GLES20;->glDeleteTextures(I[II)V

    return-void
.end method

.method private initGl()V
    .registers 13

    const/4 v0, 0x0

    :try_start_1
    invoke-static {v0}, Landroid/opengl/EGL14;->eglGetDisplay(I)Landroid/opengl/EGLDisplay;

    move-result-object v1

    iput-object v1, p0, Landroid/media/NdImageReaderGl;->dpy:Landroid/opengl/EGLDisplay;

    if-eqz v1, :cond_225

    sget-object v2, Landroid/opengl/EGL14;->EGL_NO_DISPLAY:Landroid/opengl/EGLDisplay;

    invoke-virtual {v1, v2}, Ljava/lang/Object;->equals(Ljava/lang/Object;)Z

    move-result v2

    if-eqz v2, :cond_13

    goto/16 :goto_225

    :cond_13
    const/4 v2, 0x2

    new-array v3, v2, [I

    const/4 v9, 0x1

    invoke-static {v1, v3, v0, v3, v9}, Landroid/opengl/EGL14;->eglInitialize(Landroid/opengl/EGLDisplay;[II[II)Z

    move-result v3

    if-nez v3, :cond_25

    const-string v0, "NdImageReaderGL"

    const-string v1, "eglInitialize failed"

    invoke-static {v0, v1}, Landroid/util/Log;->e(Ljava/lang/String;Ljava/lang/String;)I

    return-void

    :cond_25
    const/16 v3, 0xd

    new-array v3, v3, [I

    fill-array-data v3, :array_236

    new-array v10, v9, [Landroid/opengl/EGLConfig;

    new-array v8, v9, [I

    const/4 v4, 0x0

    const/4 v6, 0x0

    const/4 v7, 0x1

    const/4 v11, 0x0

    move-object v2, v3

    move v3, v4

    move-object v4, v10

    move v5, v6

    move v6, v7

    move-object v7, v8

    move-object v1, p0

    iget-object v1, v1, Landroid/media/NdImageReaderGl;->dpy:Landroid/opengl/EGLDisplay;

    move-object v0, v1

    move-object v1, v2

    move v2, v3

    move-object v3, v4

    move v4, v5

    move v5, v6

    move-object v6, v7

    move v7, v11

    invoke-static/range {v0 .. v7}, Landroid/opengl/EGL14;->eglChooseConfig(Landroid/opengl/EGLDisplay;[II[Landroid/opengl/EGLConfig;II[II)Z

    move-result v0

    if-eqz v0, :cond_21d

    const/4 v0, 0x0

    aget v1, v8, v0

    if-lez v1, :cond_21d

    aget-object v1, v10, v0

    if-nez v1, :cond_56

    goto/16 :goto_21d

    :cond_56
    const/4 v2, 0x3

    new-array v3, v2, [I

    fill-array-data v3, :array_254

    iget-object v4, p0, Landroid/media/NdImageReaderGl;->dpy:Landroid/opengl/EGLDisplay;

    sget-object v5, Landroid/opengl/EGL14;->EGL_NO_CONTEXT:Landroid/opengl/EGLContext;

    invoke-static {v4, v1, v5, v3, v0}, Landroid/opengl/EGL14;->eglCreateContext(Landroid/opengl/EGLDisplay;Landroid/opengl/EGLConfig;Landroid/opengl/EGLContext;[II)Landroid/opengl/EGLContext;

    move-result-object v3

    iput-object v3, p0, Landroid/media/NdImageReaderGl;->ctx:Landroid/opengl/EGLContext;

    if-eqz v3, :cond_215

    sget-object v4, Landroid/opengl/EGL14;->EGL_NO_CONTEXT:Landroid/opengl/EGLContext;

    invoke-virtual {v3, v4}, Ljava/lang/Object;->equals(Ljava/lang/Object;)Z

    move-result v3

    if-eqz v3, :cond_72

    goto/16 :goto_215

    :cond_72
    const/4 v3, 0x5

    new-array v3, v3, [I

    const/16 v4, 0x3057

    aput v4, v3, v0

    iget v4, p0, Landroid/media/NdImageReaderGl;->w:I

    aput v4, v3, v9

    const/16 v4, 0x3056

    const/4 v5, 0x2

    aput v4, v3, v5

    iget v4, p0, Landroid/media/NdImageReaderGl;->h:I

    aput v4, v3, v2

    const/16 v4, 0x3038

    const/4 v5, 0x4

    aput v4, v3, v5

    iget-object v4, p0, Landroid/media/NdImageReaderGl;->dpy:Landroid/opengl/EGLDisplay;

    invoke-static {v4, v1, v3, v0}, Landroid/opengl/EGL14;->eglCreatePbufferSurface(Landroid/opengl/EGLDisplay;Landroid/opengl/EGLConfig;[II)Landroid/opengl/EGLSurface;

    move-result-object v1

    iput-object v1, p0, Landroid/media/NdImageReaderGl;->pbuf:Landroid/opengl/EGLSurface;

    if-eqz v1, :cond_20d

    sget-object v3, Landroid/opengl/EGL14;->EGL_NO_SURFACE:Landroid/opengl/EGLSurface;

    invoke-virtual {v1, v3}, Ljava/lang/Object;->equals(Ljava/lang/Object;)Z

    move-result v1

    if-eqz v1, :cond_9f

    goto/16 :goto_20d

    :cond_9f
    iget-object v1, p0, Landroid/media/NdImageReaderGl;->dpy:Landroid/opengl/EGLDisplay;

    iget-object v3, p0, Landroid/media/NdImageReaderGl;->pbuf:Landroid/opengl/EGLSurface;

    iget-object v4, p0, Landroid/media/NdImageReaderGl;->ctx:Landroid/opengl/EGLContext;

    invoke-static {v1, v3, v3, v4}, Landroid/opengl/EGL14;->eglMakeCurrent(Landroid/opengl/EGLDisplay;Landroid/opengl/EGLSurface;Landroid/opengl/EGLSurface;Landroid/opengl/EGLContext;)Z

    move-result v1

    if-nez v1, :cond_b3

    const-string v0, "NdImageReaderGL"

    const-string v1, "eglMakeCurrent failed"

    invoke-static {v0, v1}, Landroid/util/Log;->e(Ljava/lang/String;Ljava/lang/String;)I

    return-void

    :cond_b3
    new-array v1, v9, [I

    invoke-static {v9, v1, v0}, Landroid/opengl/GLES20;->glGenTextures(I[II)V

    aget v1, v1, v0

    iput v1, p0, Landroid/media/NdImageReaderGl;->oesTex:I

    const v3, 0x8d65

    invoke-static {v3, v1}, Landroid/opengl/GLES20;->glBindTexture(II)V

    const/16 v1, 0x2801

    const/16 v4, 0x2601

    invoke-static {v3, v1, v4}, Landroid/opengl/GLES20;->glTexParameteri(III)V

    const/16 v1, 0x2800

    invoke-static {v3, v1, v4}, Landroid/opengl/GLES20;->glTexParameteri(III)V

    const/16 v1, 0x2802

    const v4, 0x812f

    invoke-static {v3, v1, v4}, Landroid/opengl/GLES20;->glTexParameteri(III)V

    const/16 v1, 0x2803

    invoke-static {v3, v1, v4}, Landroid/opengl/GLES20;->glTexParameteri(III)V

    const v1, 0x8b31

    const-string v3, "attribute vec2 aPos;\nattribute vec2 aUv;\nuniform mat4 uTexMat;\nvarying vec2 vUv;\nvoid main() {\n  gl_Position = vec4(aPos, 0.0, 1.0);\n  vUv = (uTexMat * vec4(aUv, 0.0, 1.0)).xy;\n}\n"

    invoke-static {v1, v3}, Landroid/media/NdImageReaderGl;->compileShader(ILjava/lang/String;)I

    move-result v1

    if-nez v1, :cond_e7

    return-void

    :cond_e7
    const v3, 0x8b30

    const-string v4, "#extension GL_OES_EGL_image_external : require\nprecision mediump float;\nuniform samplerExternalOES uTex;\nvarying vec2 vUv;\nvoid main() {\n  gl_FragColor = texture2D(uTex, vUv);\n}\n"

    invoke-static {v3, v4}, Landroid/media/NdImageReaderGl;->compileShader(ILjava/lang/String;)I

    move-result v3

    if-nez v3, :cond_f6

    invoke-static {v1}, Landroid/opengl/GLES20;->glDeleteShader(I)V

    return-void

    :cond_f6
    invoke-static {}, Landroid/opengl/GLES20;->glCreateProgram()I

    move-result v4

    if-nez v4, :cond_103

    invoke-static {v1}, Landroid/opengl/GLES20;->glDeleteShader(I)V

    invoke-static {v3}, Landroid/opengl/GLES20;->glDeleteShader(I)V

    return-void

    :cond_103
    invoke-static {v4, v1}, Landroid/opengl/GLES20;->glAttachShader(II)V

    invoke-static {v4, v3}, Landroid/opengl/GLES20;->glAttachShader(II)V

    invoke-static {v4}, Landroid/opengl/GLES20;->glLinkProgram(I)V

    invoke-static {v1}, Landroid/opengl/GLES20;->glDeleteShader(I)V

    invoke-static {v3}, Landroid/opengl/GLES20;->glDeleteShader(I)V

    new-array v1, v9, [I

    const v3, 0x8b82

    invoke-static {v4, v3, v1, v0}, Landroid/opengl/GLES20;->glGetProgramiv(II[II)V

    aget v1, v1, v0

    if-nez v1, :cond_13c

    new-instance v0, Ljava/lang/StringBuilder;

    invoke-direct {v0}, Ljava/lang/StringBuilder;-><init>()V

    const-string v1, "program link failed: "

    invoke-virtual {v0, v1}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    invoke-static {v4}, Landroid/opengl/GLES20;->glGetProgramInfoLog(I)Ljava/lang/String;

    move-result-object v1

    invoke-virtual {v0, v1}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    const-string v1, "NdImageReaderGL"

    invoke-virtual {v0}, Ljava/lang/StringBuilder;->toString()Ljava/lang/String;

    move-result-object v0

    invoke-static {v1, v0}, Landroid/util/Log;->e(Ljava/lang/String;Ljava/lang/String;)I

    invoke-static {v4}, Landroid/opengl/GLES20;->glDeleteProgram(I)V

    return-void

    :cond_13c
    iput v4, p0, Landroid/media/NdImageReaderGl;->prog:I

    const-string v1, "aPos"

    invoke-static {v4, v1}, Landroid/opengl/GLES20;->glGetAttribLocation(ILjava/lang/String;)I

    move-result v1

    iput v1, p0, Landroid/media/NdImageReaderGl;->aPos:I

    const-string v1, "aUv"

    invoke-static {v4, v1}, Landroid/opengl/GLES20;->glGetAttribLocation(ILjava/lang/String;)I

    move-result v1

    iput v1, p0, Landroid/media/NdImageReaderGl;->aUv:I

    const-string v1, "uTexMat"

    invoke-static {v4, v1}, Landroid/opengl/GLES20;->glGetUniformLocation(ILjava/lang/String;)I

    move-result v1

    iput v1, p0, Landroid/media/NdImageReaderGl;->uTexMat:I

    const-string v1, "uTex"

    invoke-static {v4, v1}, Landroid/opengl/GLES20;->glGetUniformLocation(ILjava/lang/String;)I

    move-result v1

    iput v1, p0, Landroid/media/NdImageReaderGl;->uTex:I

    const/16 v1, 0x8

    new-array v3, v1, [F

    fill-array-data v3, :array_25e

    invoke-static {v3}, Landroid/media/NdImageReaderGl;->makeFloatBuf([F)Ljava/nio/FloatBuffer;

    move-result-object v3

    iput-object v3, p0, Landroid/media/NdImageReaderGl;->posBuf:Ljava/nio/FloatBuffer;

    new-array v3, v1, [F

    fill-array-data v3, :array_272

    invoke-static {v3}, Landroid/media/NdImageReaderGl;->makeFloatBuf([F)Ljava/nio/FloatBuffer;

    move-result-object v3

    iput-object v3, p0, Landroid/media/NdImageReaderGl;->uvBufNormal:Ljava/nio/FloatBuffer;

    new-array v1, v1, [F

    fill-array-data v1, :array_286

    invoke-static {v1}, Landroid/media/NdImageReaderGl;->makeFloatBuf([F)Ljava/nio/FloatBuffer;

    move-result-object v1

    iput-object v1, p0, Landroid/media/NdImageReaderGl;->uvBuf180:Ljava/nio/FloatBuffer;

    iget v1, p0, Landroid/media/NdImageReaderGl;->w:I

    iget v3, p0, Landroid/media/NdImageReaderGl;->h:I

    mul-int/2addr v1, v3

    const/4 v4, 0x4

    mul-int/2addr v1, v4

    const/4 v2, 0x2

    new-array v3, v2, [Ljava/nio/ByteBuffer;

    :goto_18b
    if-ge v0, v2, :cond_196

    invoke-static {v1}, Ljava/nio/ByteBuffer;->allocateDirect(I)Ljava/nio/ByteBuffer;

    move-result-object v4

    aput-object v4, v3, v0

    add-int/lit8 v0, v0, 0x1

    goto :goto_18b

    :cond_196
    iput-object v3, p0, Landroid/media/NdImageReaderGl;->pool:[Ljava/nio/ByteBuffer;

    const/4 v0, 0x0

    new-array v3, v2, [Ljava/nio/ByteBuffer;

    :goto_19b
    if-ge v0, v2, :cond_1a6

    invoke-static {v1}, Ljava/nio/ByteBuffer;->allocateDirect(I)Ljava/nio/ByteBuffer;

    move-result-object v4

    aput-object v4, v3, v0

    add-int/lit8 v0, v0, 0x1

    goto :goto_19b

    :cond_1a6
    new-array v0, v2, [Ljava/lang/Object;

    const/4 v4, 0x0

    aput-object v3, v0, v4

    new-array v3, v2, [I

    const/4 v4, 0x1

    aput-object v3, v0, v4

    iput-object v0, p0, Landroid/media/NdImageReaderGl;->copyPoolSlot:[Ljava/lang/Object;

    new-instance v0, Landroid/graphics/SurfaceTexture;

    iget v1, p0, Landroid/media/NdImageReaderGl;->oesTex:I

    invoke-direct {v0, v1}, Landroid/graphics/SurfaceTexture;-><init>(I)V

    iget v1, p0, Landroid/media/NdImageReaderGl;->w:I

    iget v2, p0, Landroid/media/NdImageReaderGl;->h:I

    invoke-virtual {v0, v1, v2}, Landroid/graphics/SurfaceTexture;->setDefaultBufferSize(II)V

    invoke-virtual {v0, p0}, Landroid/graphics/SurfaceTexture;->setOnFrameAvailableListener(Landroid/graphics/SurfaceTexture$OnFrameAvailableListener;)V

    iput-object v0, p0, Landroid/media/NdImageReaderGl;->st:Landroid/graphics/SurfaceTexture;

    new-instance v1, Landroid/view/Surface;

    invoke-direct {v1, v0}, Landroid/view/Surface;-><init>(Landroid/graphics/SurfaceTexture;)V

    iput-object v1, p0, Landroid/media/NdImageReaderGl;->surface:Landroid/view/Surface;

    new-instance v0, Ljava/lang/StringBuilder;

    invoke-direct {v0}, Ljava/lang/StringBuilder;-><init>()V

    const-string v1, "init ok "

    invoke-virtual {v0, v1}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    iget v1, p0, Landroid/media/NdImageReaderGl;->w:I

    invoke-virtual {v0, v1}, Ljava/lang/StringBuilder;->append(I)Ljava/lang/StringBuilder;

    const-string v1, "x"

    invoke-virtual {v0, v1}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    iget v1, p0, Landroid/media/NdImageReaderGl;->h:I

    invoke-virtual {v0, v1}, Ljava/lang/StringBuilder;->append(I)Ljava/lang/StringBuilder;

    const-string v1, " fmt="

    invoke-virtual {v0, v1}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    iget v1, p0, Landroid/media/NdImageReaderGl;->format:I

    invoke-virtual {v0, v1}, Ljava/lang/StringBuilder;->append(I)Ljava/lang/StringBuilder;

    const-string v1, " tex="

    invoke-virtual {v0, v1}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    iget v1, p0, Landroid/media/NdImageReaderGl;->oesTex:I

    invoke-virtual {v0, v1}, Ljava/lang/StringBuilder;->append(I)Ljava/lang/StringBuilder;

    const-string v1, " prog="

    invoke-virtual {v0, v1}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    iget v1, p0, Landroid/media/NdImageReaderGl;->prog:I

    invoke-virtual {v0, v1}, Ljava/lang/StringBuilder;->append(I)Ljava/lang/StringBuilder;

    const-string v1, "NdImageReaderGL"

    invoke-virtual {v0}, Ljava/lang/StringBuilder;->toString()Ljava/lang/String;

    move-result-object v0

    invoke-static {v1, v0}, Landroid/util/Log;->i(Ljava/lang/String;Ljava/lang/String;)I

    goto :goto_235

    :cond_20d
    :goto_20d
    const-string v0, "NdImageReaderGL"

    const-string v1, "eglCreatePbufferSurface failed"

    invoke-static {v0, v1}, Landroid/util/Log;->e(Ljava/lang/String;Ljava/lang/String;)I

    return-void

    :cond_215
    :goto_215
    const-string v0, "NdImageReaderGL"

    const-string v1, "eglCreateContext failed"

    invoke-static {v0, v1}, Landroid/util/Log;->e(Ljava/lang/String;Ljava/lang/String;)I

    return-void

    :cond_21d
    :goto_21d
    const-string v0, "NdImageReaderGL"

    const-string v1, "eglChooseConfig failed"

    invoke-static {v0, v1}, Landroid/util/Log;->e(Ljava/lang/String;Ljava/lang/String;)I

    return-void

    :cond_225
    :goto_225
    const-string v0, "NdImageReaderGL"

    const-string v1, "eglGetDisplay failed"

    invoke-static {v0, v1}, Landroid/util/Log;->e(Ljava/lang/String;Ljava/lang/String;)I
    :try_end_22c
    .catch Ljava/lang/Throwable; {:try_start_1 .. :try_end_22c} :catch_22d

    return-void

    :catch_22d
    move-exception v0

    const-string v1, "NdImageReaderGL"

    const-string v2, "initGl exception"

    invoke-static {v1, v2, v0}, Landroid/util/Log;->e(Ljava/lang/String;Ljava/lang/String;Ljava/lang/Throwable;)I

    :goto_235
    return-void

    :array_236
    .array-data 4
        0x3033
        0x1
        0x3040
        0x4
        0x3024
        0x8
        0x3023
        0x8
        0x3022
        0x8
        0x3021
        0x8
        0x3038
    .end array-data

    :array_254
    .array-data 4
        0x3098
        0x2
        0x3038
    .end array-data

    :array_25e
    .array-data 4
        -0x40800000    # -1.0f
        -0x40800000    # -1.0f
        0x3f800000    # 1.0f
        -0x40800000    # -1.0f
        -0x40800000    # -1.0f
        0x3f800000    # 1.0f
        0x3f800000    # 1.0f
        0x3f800000    # 1.0f
    .end array-data

    :array_272
    .array-data 4
        0x0
        0x3f800000    # 1.0f
        0x3f800000    # 1.0f
        0x3f800000    # 1.0f
        0x0
        0x0
        0x3f800000    # 1.0f
        0x0
    .end array-data

    :array_286
    .array-data 4
        0x3f800000    # 1.0f
        0x0
        0x0
        0x0
        0x3f800000    # 1.0f
        0x3f800000    # 1.0f
        0x0
        0x3f800000    # 1.0f
    .end array-data
.end method

.method private static makeFloatBuf([F)Ljava/nio/FloatBuffer;
    .registers 3

    array-length v0, p0

    mul-int/lit8 v0, v0, 0x4

    invoke-static {v0}, Ljava/nio/ByteBuffer;->allocateDirect(I)Ljava/nio/ByteBuffer;

    move-result-object v0

    invoke-static {}, Ljava/nio/ByteOrder;->nativeOrder()Ljava/nio/ByteOrder;

    move-result-object v1

    invoke-virtual {v0, v1}, Ljava/nio/ByteBuffer;->order(Ljava/nio/ByteOrder;)Ljava/nio/ByteBuffer;

    move-result-object v0

    invoke-virtual {v0}, Ljava/nio/ByteBuffer;->asFloatBuffer()Ljava/nio/FloatBuffer;

    move-result-object v0

    invoke-virtual {v0, p0}, Ljava/nio/FloatBuffer;->put([F)Ljava/nio/FloatBuffer;

    const/4 p0, 0x0

    invoke-virtual {v0, p0}, Ljava/nio/FloatBuffer;->position(I)Ljava/nio/Buffer;

    return-object v0
.end method

.method private releaseGl()V
    .registers 6

    const/4 v0, 0x0

    :try_start_1
    iget-object v1, p0, Landroid/media/NdImageReaderGl;->surface:Landroid/view/Surface;

    if-eqz v1, :cond_c

    invoke-virtual {v1}, Landroid/view/Surface;->release()V

    iput-object v0, p0, Landroid/media/NdImageReaderGl;->surface:Landroid/view/Surface;
    :try_end_a
    .catch Ljava/lang/Throwable; {:try_start_1 .. :try_end_a} :catch_b

    goto :goto_c

    :catch_b
    move-exception v1

    :cond_c
    :goto_c
    :try_start_c
    iget-object v1, p0, Landroid/media/NdImageReaderGl;->st:Landroid/graphics/SurfaceTexture;

    if-eqz v1, :cond_1a

    invoke-virtual {v1, v0}, Landroid/graphics/SurfaceTexture;->setOnFrameAvailableListener(Landroid/graphics/SurfaceTexture$OnFrameAvailableListener;)V

    invoke-virtual {v1}, Landroid/graphics/SurfaceTexture;->release()V

    iput-object v0, p0, Landroid/media/NdImageReaderGl;->st:Landroid/graphics/SurfaceTexture;
    :try_end_18
    .catch Ljava/lang/Throwable; {:try_start_c .. :try_end_18} :catch_19

    goto :goto_1a

    :catch_19
    move-exception v1

    :cond_1a
    :goto_1a
    iget-object v1, p0, Landroid/media/NdImageReaderGl;->dpy:Landroid/opengl/EGLDisplay;

    if-eqz v1, :cond_69

    iget-object v2, p0, Landroid/media/NdImageReaderGl;->ctx:Landroid/opengl/EGLContext;

    if-eqz v2, :cond_69

    const/4 v3, 0x0

    :try_start_23
    iget-object v4, p0, Landroid/media/NdImageReaderGl;->pbuf:Landroid/opengl/EGLSurface;

    if-eqz v4, :cond_2a

    invoke-static {v1, v4, v4, v2}, Landroid/opengl/EGL14;->eglMakeCurrent(Landroid/opengl/EGLDisplay;Landroid/opengl/EGLSurface;Landroid/opengl/EGLSurface;Landroid/opengl/EGLContext;)Z

    :cond_2a
    iget v2, p0, Landroid/media/NdImageReaderGl;->prog:I

    if-eqz v2, :cond_33

    invoke-static {v2}, Landroid/opengl/GLES20;->glDeleteProgram(I)V

    iput v3, p0, Landroid/media/NdImageReaderGl;->prog:I

    :cond_33
    iget v2, p0, Landroid/media/NdImageReaderGl;->oesTex:I

    if-eqz v2, :cond_43

    const/4 v4, 0x1

    new-array v4, v4, [I

    aput v2, v4, v3

    invoke-static {v4, v3}, Landroid/media/NdImageReaderGl;->deleteOneTex([II)V

    iput v3, p0, Landroid/media/NdImageReaderGl;->oesTex:I
    :try_end_41
    .catch Ljava/lang/Throwable; {:try_start_23 .. :try_end_41} :catch_42

    goto :goto_43

    :catch_42
    move-exception v2

    :cond_43
    :goto_43
    :try_start_43
    sget-object v2, Landroid/opengl/EGL14;->EGL_NO_SURFACE:Landroid/opengl/EGLSurface;

    sget-object v4, Landroid/opengl/EGL14;->EGL_NO_CONTEXT:Landroid/opengl/EGLContext;

    invoke-static {v1, v2, v2, v4}, Landroid/opengl/EGL14;->eglMakeCurrent(Landroid/opengl/EGLDisplay;Landroid/opengl/EGLSurface;Landroid/opengl/EGLSurface;Landroid/opengl/EGLContext;)Z
    :try_end_4a
    .catch Ljava/lang/Throwable; {:try_start_43 .. :try_end_4a} :catch_4b

    goto :goto_4c

    :catch_4b
    move-exception v2

    :goto_4c
    :try_start_4c
    iget-object v2, p0, Landroid/media/NdImageReaderGl;->pbuf:Landroid/opengl/EGLSurface;

    if-eqz v2, :cond_57

    invoke-static {v1, v2}, Landroid/opengl/EGL14;->eglDestroySurface(Landroid/opengl/EGLDisplay;Landroid/opengl/EGLSurface;)Z

    iput-object v0, p0, Landroid/media/NdImageReaderGl;->pbuf:Landroid/opengl/EGLSurface;
    :try_end_55
    .catch Ljava/lang/Throwable; {:try_start_4c .. :try_end_55} :catch_56

    goto :goto_57

    :catch_56
    move-exception v2

    :cond_57
    :goto_57
    :try_start_57
    iget-object v2, p0, Landroid/media/NdImageReaderGl;->ctx:Landroid/opengl/EGLContext;

    if-eqz v2, :cond_62

    invoke-static {v1, v2}, Landroid/opengl/EGL14;->eglDestroyContext(Landroid/opengl/EGLDisplay;Landroid/opengl/EGLContext;)Z

    iput-object v0, p0, Landroid/media/NdImageReaderGl;->ctx:Landroid/opengl/EGLContext;
    :try_end_60
    .catch Ljava/lang/Throwable; {:try_start_57 .. :try_end_60} :catch_61

    goto :goto_62

    :catch_61
    move-exception v1

    :cond_62
    :goto_62
    :try_start_62
    invoke-static {}, Landroid/opengl/EGL14;->eglReleaseThread()Z
    :try_end_65
    .catch Ljava/lang/Throwable; {:try_start_62 .. :try_end_65} :catch_66

    goto :goto_67

    :catch_66
    move-exception v1

    :goto_67
    iput-object v0, p0, Landroid/media/NdImageReaderGl;->dpy:Landroid/opengl/EGLDisplay;

    :cond_69
    iput-object v0, p0, Landroid/media/NdImageReaderGl;->pool:[Ljava/nio/ByteBuffer;

    iput-object v0, p0, Landroid/media/NdImageReaderGl;->copyPoolSlot:[Ljava/lang/Object;

    :try_start_6d
    iget-object v1, p0, Landroid/media/NdImageReaderGl;->thread:Landroid/os/HandlerThread;

    if-eqz v1, :cond_78

    invoke-virtual {v1}, Landroid/os/HandlerThread;->quit()Z

    iput-object v0, p0, Landroid/media/NdImageReaderGl;->thread:Landroid/os/HandlerThread;
    :try_end_76
    .catch Ljava/lang/Throwable; {:try_start_6d .. :try_end_76} :catch_77

    goto :goto_78

    :catch_77
    move-exception v0

    :cond_78
    :goto_78
    return-void
.end method


# virtual methods
.method close()V
    .registers 3

    iget-boolean v0, p0, Landroid/media/NdImageReaderGl;->closed:Z

    if-eqz v0, :cond_5

    return-void

    :cond_5
    const/4 v0, 0x1

    iput-boolean v0, p0, Landroid/media/NdImageReaderGl;->closed:Z

    iget-object v1, p0, Landroid/media/NdImageReaderGl;->handler:Landroid/os/Handler;

    if-eqz v1, :cond_11

    iput v0, p0, Landroid/media/NdImageReaderGl;->runMode:I

    invoke-virtual {v1, p0}, Landroid/os/Handler;->post(Ljava/lang/Runnable;)Z

    :cond_11
    return-void
.end method

.method public onFrameAvailable(Landroid/graphics/SurfaceTexture;)V
    .registers 15

    iget-boolean v0, p0, Landroid/media/NdImageReaderGl;->closed:Z

    if-nez v0, :cond_185

    iget-object v0, p0, Landroid/media/NdImageReaderGl;->reader:Landroid/media/ImageReader;

    invoke-virtual {v0}, Landroid/media/ImageReader;->ndIsClosed()Z

    move-result v0

    if-eqz v0, :cond_e

    goto/16 :goto_185

    :cond_e
    iget-object v0, p0, Landroid/media/NdImageReaderGl;->dpy:Landroid/opengl/EGLDisplay;

    if-eqz v0, :cond_185

    iget-object v1, p0, Landroid/media/NdImageReaderGl;->ctx:Landroid/opengl/EGLContext;

    if-eqz v1, :cond_185

    iget-object v2, p0, Landroid/media/NdImageReaderGl;->pbuf:Landroid/opengl/EGLSurface;

    if-eqz v2, :cond_185

    iget-object v3, p0, Landroid/media/NdImageReaderGl;->st:Landroid/graphics/SurfaceTexture;

    if-eqz v3, :cond_185

    :try_start_1e
    invoke-static {v0, v2, v2, v1}, Landroid/opengl/EGL14;->eglMakeCurrent(Landroid/opengl/EGLDisplay;Landroid/opengl/EGLSurface;Landroid/opengl/EGLSurface;Landroid/opengl/EGLContext;)Z

    invoke-virtual {v3}, Landroid/graphics/SurfaceTexture;->updateTexImage()V

    iget-object v4, p0, Landroid/media/NdImageReaderGl;->reader:Landroid/media/ImageReader;

    invoke-virtual {v4}, Landroid/media/ImageReader;->ndHasListener()Z

    move-result v4

    if-nez v4, :cond_2d

    return-void

    :cond_2d
    invoke-static {}, Landroid/os/SystemClock;->uptimeMillis()J

    move-result-wide v11

    iget-wide v4, p0, Landroid/media/NdImageReaderGl;->lastFrameMs:J

    sub-long v6, v11, v4

    const-wide/16 v8, 0x3c

    cmp-long v4, v6, v8

    if-gez v4, :cond_3c

    return-void

    :cond_3c
    iput-wide v11, p0, Landroid/media/NdImageReaderGl;->lastFrameMs:J

    iget-object v0, p0, Landroid/media/NdImageReaderGl;->texMat:[F

    invoke-virtual {v3, v0}, Landroid/graphics/SurfaceTexture;->getTransformMatrix([F)V

    iget v0, p0, Landroid/media/NdImageReaderGl;->w:I

    iget v1, p0, Landroid/media/NdImageReaderGl;->h:I

    const/4 v2, 0x0

    invoke-static {v2, v2, v0, v1}, Landroid/opengl/GLES20;->glViewport(IIII)V

    iget v0, p0, Landroid/media/NdImageReaderGl;->prog:I

    invoke-static {v0}, Landroid/opengl/GLES20;->glUseProgram(I)V

    const v0, 0x84c0

    invoke-static {v0}, Landroid/opengl/GLES20;->glActiveTexture(I)V

    const v0, 0x8d65

    iget v1, p0, Landroid/media/NdImageReaderGl;->oesTex:I

    invoke-static {v0, v1}, Landroid/opengl/GLES20;->glBindTexture(II)V

    iget v0, p0, Landroid/media/NdImageReaderGl;->uTex:I

    invoke-static {v0, v2}, Landroid/opengl/GLES20;->glUniform1i(II)V

    iget v0, p0, Landroid/media/NdImageReaderGl;->uTexMat:I

    iget-object v1, p0, Landroid/media/NdImageReaderGl;->texMat:[F

    const/4 v4, 0x1

    invoke-static {v0, v4, v2, v1, v2}, Landroid/opengl/GLES20;->glUniformMatrix4fv(IIZ[FI)V

    iget-object v10, p0, Landroid/media/NdImageReaderGl;->posBuf:Ljava/nio/FloatBuffer;

    invoke-virtual {v10, v2}, Ljava/nio/FloatBuffer;->position(I)Ljava/nio/Buffer;

    iget v5, p0, Landroid/media/NdImageReaderGl;->aPos:I

    invoke-static {v5}, Landroid/opengl/GLES20;->glEnableVertexAttribArray(I)V

    const/4 v6, 0x2

    const/16 v7, 0x1406

    const/4 v8, 0x0

    const/4 v9, 0x0

    invoke-static/range {v5 .. v10}, Landroid/opengl/GLES20;->glVertexAttribPointer(IIIZILjava/nio/Buffer;)V

    sget v0, Landroid/hardware/Camera;->ndWeChatVoipMode:I

    if-lez v0, :cond_84

    iput v0, p0, Landroid/media/NdImageReaderGl;->latchedVoipMode:I

    goto :goto_86

    :cond_84
    iget v0, p0, Landroid/media/NdImageReaderGl;->latchedVoipMode:I

    :goto_86
    const/4 v1, 0x2

    if-ne v0, v1, :cond_8c

    iget-object v1, p0, Landroid/media/NdImageReaderGl;->uvBuf180:Ljava/nio/FloatBuffer;

    goto :goto_8e

    :cond_8c
    iget-object v1, p0, Landroid/media/NdImageReaderGl;->uvBufNormal:Ljava/nio/FloatBuffer;

    :goto_8e
    move-object v10, v1

    invoke-virtual {v10, v2}, Ljava/nio/FloatBuffer;->position(I)Ljava/nio/Buffer;

    iget v5, p0, Landroid/media/NdImageReaderGl;->aUv:I

    invoke-static {v5}, Landroid/opengl/GLES20;->glEnableVertexAttribArray(I)V

    const/4 v6, 0x2

    const/16 v7, 0x1406

    const/4 v8, 0x0

    const/4 v9, 0x0

    invoke-static/range {v5 .. v10}, Landroid/opengl/GLES20;->glVertexAttribPointer(IIIZILjava/nio/Buffer;)V

    const/4 v1, 0x5

    const/4 v5, 0x4

    invoke-static {v1, v2, v5}, Landroid/opengl/GLES20;->glDrawArrays(III)V

    iget-object v1, p0, Landroid/media/NdImageReaderGl;->pool:[Ljava/nio/ByteBuffer;

    if-nez v1, :cond_a9

    return-void

    :cond_a9
    iget v6, p0, Landroid/media/NdImageReaderGl;->poolIdx:I

    aget-object v10, v1, v6

    add-int/2addr v6, v4

    array-length v1, v1

    rem-int/2addr v6, v1

    iput v6, p0, Landroid/media/NdImageReaderGl;->poolIdx:I

    invoke-virtual {v10}, Ljava/nio/ByteBuffer;->clear()Ljava/nio/Buffer;

    const/16 v1, 0xd05

    invoke-static {v1, v5}, Landroid/opengl/GLES20;->glPixelStorei(II)V

    const/4 v4, 0x0

    const/4 v5, 0x0

    iget v6, p0, Landroid/media/NdImageReaderGl;->w:I

    iget v7, p0, Landroid/media/NdImageReaderGl;->h:I

    const/16 v8, 0x1908

    const/16 v9, 0x1401

    invoke-static/range {v4 .. v10}, Landroid/opengl/GLES20;->glReadPixels(IIIIIILjava/nio/Buffer;)V

    iget v1, p0, Landroid/media/NdImageReaderGl;->frameCount:I

    add-int/lit8 v1, v1, 0x1

    iput v1, p0, Landroid/media/NdImageReaderGl;->frameCount:I

    const/4 v4, 0x1

    invoke-virtual {v10}, Ljava/nio/ByteBuffer;->duplicate()Ljava/nio/ByteBuffer;

    move-result-object v0

    invoke-virtual {v0, v2}, Ljava/nio/ByteBuffer;->position(I)Ljava/nio/Buffer;

    iget v1, p0, Landroid/media/NdImageReaderGl;->w:I

    iget v5, p0, Landroid/media/NdImageReaderGl;->h:I

    mul-int/2addr v1, v5

    const/4 v5, 0x4

    mul-int/2addr v1, v5

    invoke-virtual {v0, v1}, Ljava/nio/ByteBuffer;->limit(I)Ljava/nio/Buffer;

    iget v1, p0, Landroid/media/NdImageReaderGl;->w:I

    mul-int/2addr v1, v5

    invoke-static {v0, v1, v5}, Landroid/media/Image$Plane;->ndCreate(Ljava/nio/ByteBuffer;II)Landroid/media/Image$Plane;

    move-result-object v0

    new-array v10, v4, [Landroid/media/Image$Plane;

    aput-object v0, v10, v2

    iget v5, p0, Landroid/media/NdImageReaderGl;->w:I

    iget v6, p0, Landroid/media/NdImageReaderGl;->h:I

    iget v7, p0, Landroid/media/NdImageReaderGl;->format:I

    invoke-virtual {v3}, Landroid/graphics/SurfaceTexture;->getTimestamp()J

    move-result-wide v8

    invoke-static/range {v5 .. v10}, Landroid/media/Image;->ndCreate(IIIJ[Landroid/media/Image$Plane;)Landroid/media/Image;

    move-result-object v0

    iget-object v1, p0, Landroid/media/NdImageReaderGl;->reader:Landroid/media/ImageReader;

    iget-object v2, p0, Landroid/media/NdImageReaderGl;->copyPoolSlot:[Ljava/lang/Object;
    :try_end_fc
    .catch Ljava/lang/Throwable; {:try_start_1e .. :try_end_fc} :catch_17d

    if-eqz v2, :cond_114

    :try_start_fe
    invoke-static {v2}, Ljava/nio/ByteBuffer;->ndEnterPool([Ljava/lang/Object;)V

    invoke-virtual {v1, v0}, Landroid/media/ImageReader;->ndDeliver(Landroid/media/Image;)V
    :try_end_104
    .catchall {:try_start_fe .. :try_end_104} :catchall_108

    invoke-static {v2}, Ljava/nio/ByteBuffer;->ndExitPool([Ljava/lang/Object;)V

    goto :goto_117

    :catchall_108
    move-exception v0

    invoke-static {v2}, Ljava/nio/ByteBuffer;->ndExitPool([Ljava/lang/Object;)V

    const-string v1, "NdImageReaderGL"

    const-string v2, "onFrameAvailable exception"

    invoke-static {v1, v2, v0}, Landroid/util/Log;->e(Ljava/lang/String;Ljava/lang/String;Ljava/lang/Throwable;)I

    return-void

    :cond_114
    :try_start_114
    invoke-virtual {v1, v0}, Landroid/media/ImageReader;->ndDeliver(Landroid/media/Image;)V

    :goto_117
    iget v1, p0, Landroid/media/NdImageReaderGl;->frameCount:I

    const/4 v4, 0x1

    if-eq v1, v4, :cond_120

    rem-int/lit16 v5, v1, 0x96

    if-nez v5, :cond_185

    :cond_120
    invoke-static {}, Landroid/os/SystemClock;->uptimeMillis()J

    move-result-wide v6

    sub-long/2addr v6, v11

    new-instance v5, Ljava/lang/StringBuilder;

    invoke-direct {v5}, Ljava/lang/StringBuilder;-><init>()V

    const-string v0, "frame #"

    invoke-virtual {v5, v0}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    invoke-virtual {v5, v1}, Ljava/lang/StringBuilder;->append(I)Ljava/lang/StringBuilder;

    const-string v1, " "

    invoke-virtual {v5, v1}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    iget v1, p0, Landroid/media/NdImageReaderGl;->w:I

    invoke-virtual {v5, v1}, Ljava/lang/StringBuilder;->append(I)Ljava/lang/StringBuilder;

    const-string v1, "x"

    invoke-virtual {v5, v1}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    iget v1, p0, Landroid/media/NdImageReaderGl;->h:I

    invoke-virtual {v5, v1}, Ljava/lang/StringBuilder;->append(I)Ljava/lang/StringBuilder;

    const-string v1, " mode="

    invoke-virtual {v5, v1}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    iget v0, p0, Landroid/media/NdImageReaderGl;->latchedVoipMode:I

    invoke-virtual {v5, v0}, Ljava/lang/StringBuilder;->append(I)Ljava/lang/StringBuilder;

    const-string v0, " m5="

    invoke-virtual {v5, v0}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    iget-object v0, p0, Landroid/media/NdImageReaderGl;->texMat:[F

    const/4 v1, 0x5

    aget v0, v0, v1

    invoke-virtual {v5, v0}, Ljava/lang/StringBuilder;->append(F)Ljava/lang/StringBuilder;

    const-string v0, " m13="

    invoke-virtual {v5, v0}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    iget-object v0, p0, Landroid/media/NdImageReaderGl;->texMat:[F

    const/16 v1, 0xd

    aget v0, v0, v1

    invoke-virtual {v5, v0}, Ljava/lang/StringBuilder;->append(F)Ljava/lang/StringBuilder;

    const-string v0, " ms="

    invoke-virtual {v5, v0}, Ljava/lang/StringBuilder;->append(Ljava/lang/String;)Ljava/lang/StringBuilder;

    invoke-virtual {v5, v6, v7}, Ljava/lang/StringBuilder;->append(J)Ljava/lang/StringBuilder;

    const-string v0, "NdImageReaderGL"

    invoke-virtual {v5}, Ljava/lang/StringBuilder;->toString()Ljava/lang/String;

    move-result-object v1

    invoke-static {v0, v1}, Landroid/util/Log;->i(Ljava/lang/String;Ljava/lang/String;)I
    :try_end_17c
    .catch Ljava/lang/Throwable; {:try_start_114 .. :try_end_17c} :catch_17d

    goto :goto_185

    :catch_17d
    move-exception v0

    const-string v1, "NdImageReaderGL"

    const-string v2, "onFrameAvailable exception"

    invoke-static {v1, v2, v0}, Landroid/util/Log;->e(Ljava/lang/String;Ljava/lang/String;Ljava/lang/Throwable;)I

    :cond_185
    :goto_185
    return-void
.end method

.method public run()V
    .registers 3

    iget v0, p0, Landroid/media/NdImageReaderGl;->runMode:I

    if-nez v0, :cond_14

    :try_start_4
    invoke-direct {p0}, Landroid/media/NdImageReaderGl;->initGl()V
    :try_end_7
    .catchall {:try_start_4 .. :try_end_7} :catchall_d

    iget-object v0, p0, Landroid/media/NdImageReaderGl;->initLatch:Ljava/util/concurrent/CountDownLatch;

    invoke-virtual {v0}, Ljava/util/concurrent/CountDownLatch;->countDown()V

    return-void

    :catchall_d
    move-exception v0

    iget-object v1, p0, Landroid/media/NdImageReaderGl;->initLatch:Ljava/util/concurrent/CountDownLatch;

    invoke-virtual {v1}, Ljava/util/concurrent/CountDownLatch;->countDown()V

    throw v0

    :cond_14
    invoke-direct {p0}, Landroid/media/NdImageReaderGl;->releaseGl()V

    return-void
.end method

.method start()Landroid/view/Surface;
    .registers 5

    new-instance v0, Landroid/os/HandlerThread;

    const-string v1, "NdImageReaderGL"

    invoke-direct {v0, v1}, Landroid/os/HandlerThread;-><init>(Ljava/lang/String;)V

    iput-object v0, p0, Landroid/media/NdImageReaderGl;->thread:Landroid/os/HandlerThread;

    invoke-virtual {v0}, Landroid/os/HandlerThread;->start()V

    new-instance v1, Landroid/os/Handler;

    invoke-virtual {v0}, Landroid/os/HandlerThread;->getLooper()Landroid/os/Looper;

    move-result-object v0

    invoke-direct {v1, v0}, Landroid/os/Handler;-><init>(Landroid/os/Looper;)V

    iput-object v1, p0, Landroid/media/NdImageReaderGl;->handler:Landroid/os/Handler;

    const/4 v0, 0x0

    iput v0, p0, Landroid/media/NdImageReaderGl;->runMode:I

    invoke-virtual {v1, p0}, Landroid/os/Handler;->post(Ljava/lang/Runnable;)Z

    :try_start_1d
    iget-object v0, p0, Landroid/media/NdImageReaderGl;->initLatch:Ljava/util/concurrent/CountDownLatch;

    const-wide/16 v1, 0x5

    sget-object v3, Ljava/util/concurrent/TimeUnit;->SECONDS:Ljava/util/concurrent/TimeUnit;

    invoke-virtual {v0, v1, v2, v3}, Ljava/util/concurrent/CountDownLatch;->await(JLjava/util/concurrent/TimeUnit;)Z
    :try_end_26
    .catch Ljava/lang/InterruptedException; {:try_start_1d .. :try_end_26} :catch_27

    goto :goto_28

    :catch_27
    move-exception v0

    :goto_28
    iget-object v0, p0, Landroid/media/NdImageReaderGl;->surface:Landroid/view/Surface;

    if-nez v0, :cond_30

    invoke-virtual {p0}, Landroid/media/NdImageReaderGl;->close()V

    const/4 v0, 0x0

    :cond_30
    return-object v0
.end method
