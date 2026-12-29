package app.jingshi.jingshi

import android.app.Activity
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.StatFs
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private var waiting: MethodChannel.Result? = null
    private val importing = AtomicBoolean(false)
    private val cancelled = AtomicBoolean(false)
    private val consentRequest = 7245

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        val messenger = engine.dartExecutor.binaryMessenger
        EventChannel(messenger, "app.jingshi/pcm").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(args: Any?, events: EventChannel.EventSink?) { CaptureService.sink = events }
            override fun onCancel(args: Any?) {
                CaptureService.sink = null
                stopService(Intent(this@MainActivity, CaptureService::class.java))
            }
        })
        MethodChannel(messenger, "app.jingshi/device").setMethodCallHandler { call, result ->
            try {
                when(call.method) {
                    "features" -> result.success(Build.VERSION.SDK_INT >= 29)
                    "available" -> result.success(StatFs(filesDir.absolutePath).availableBytes)
                    "modelDirectory" -> async(result) { prepareModel() }
                    "start" -> {
                        if (waiting!=null || CaptureService.reply!=null || CaptureService.current!=null) {
                            result.error("busy","请先结束上一次录音",null)
                        } else if(call.argument<Boolean>("system")==true) {
                            require(Build.VERSION.SDK_INT>=29) { "系统声音需要 Android 10 及以上版本" }
                            val pm=getSystemService(MediaProjectionManager::class.java)
                            waiting=result
                            try { startActivityForResult(pm.createScreenCaptureIntent(),consentRequest) }
                            catch(e:Exception) { waiting=null; throw e }
                        } else launchCapture(result,null)
                    }
                    "pause","resume" -> {
                        val service=CaptureService.current ?: error("录音已停止")
                        service.setPaused(call.method=="pause")
                        result.success(null)
                    }
                    "stop" -> {
                        CaptureService.current?.finish(false)
                        stopService(Intent(this,CaptureService::class.java))
                        result.success(null)
                    }
                    "convert" -> {
                        val source=call.argument<String>("source")!!
                        val target=File(cacheDir,"media-${System.nanoTime()}.pcm")
                        check(importing.compareAndSet(false,true)) { "已有文件正在读取" }
                        cancelled.set(false)
                        async(result) {
                            try {
                                MediaImport.decode(source,target,cancelled)
                                target.absolutePath
                            } catch(e:Throwable) { target.delete(); throw e }
                            finally { importing.set(false) }
                        }
                    }
                    "cancelConvert" -> {cancelled.set(true); result.success(null)}
                    else -> result.notImplemented()
                }
            } catch(e:Exception){ result.error("device", e.localizedMessage,null) }
        }
    }

    private fun async(result:MethodChannel.Result,block:()->String) {
        thread(name="Jingshi file") {
            try {
                val path=block()
                runOnUiThread { result.success(path) }
            } catch(t:Throwable){
                runOnUiThread { result.error("file",t.localizedMessage,null) }
            }
        }
    }

    // Stream the large asset to disk outside the UI isolate. A partially
    // copied model is never exposed to the inference library.
    private fun prepareModel():String {
        val dir=File(noBackupFilesDir,"sensevoice-20240717").apply { mkdirs() }
        for((name,size) in mapOf("model.int8.onnx" to 239233841L, "tokens.txt" to 315894L, "features.f32" to 4480L)){
            val out=File(dir,name)
            if(out.length()==size) continue
            check(dir.usableSpace > size + 32L*1024*1024) {"空间不足，请至少留出 300 MB"}
            val tmp=File(dir,"$name.partial")
            try{
                assets.open("flutter_assets/assets/asr/$name").use { input ->
                    tmp.outputStream().use { f -> input.copyTo(f,256*1024);f.fd.sync() }
                }
                check(tmp.length()==size && tmp.renameTo(out)) { "模型文件准备失败，请检查剩余空间" }
            }finally{ tmp.delete() }
        }
        return dir.absolutePath
    }
    private fun launchCapture(result:MethodChannel.Result,data:Intent?) {
        val intent=Intent(this,CaptureService::class.java)
        if(data!=null)intent.putExtra("projection",data)
        CaptureService.reply=result
        try {
            if(Build.VERSION.SDK_INT>=26)startForegroundService(intent) else startService(intent)
        }catch(e:Exception){ CaptureService.reply=null;result.error("foreground", e.localizedMessage,null) }
    }
    override fun onActivityResult(requestCode:Int, resultCode:Int, data:Intent?) {
        if(requestCode==consentRequest) {
            val r=waiting ?: return
            waiting=null
            if(resultCode==Activity.RESULT_OK && data!=null)launchCapture(r,data)
            else r.error("permission","已取消系统声音授权",null)
            return
        }
        super.onActivityResult(requestCode,resultCode,data)
    }
    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        cancelled.set(true)
        CaptureService.sink=null
        CaptureService.reply=null
        stopService(Intent(this,CaptureService::class.java))
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
