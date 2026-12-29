package app.jingshi.jingshi

import android.annotation.SuppressLint
import android.app.*
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.*
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.*
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread
import kotlin.math.max

class CaptureService: Service() {
    companion object {
        var sink: EventChannel.EventSink? = null
        var reply: MethodChannel.Result? = null
        var current: CaptureService? = null
        private const val CHANNEL="jingshi_recording"
        private const val STATUS=40000
    }
    private val main=Handler(Looper.getMainLooper())
    private var wake:PowerManager.WakeLock?=null
    private var projection:MediaProjection?=null
    private var recorder:AudioRecord?=null
    private var worker:Thread?=null
    private var system=false
    @Volatile private var reading=false
    @Volatile private var generation=0
    private var released=false
    private val callback=object:MediaProjection.Callback(){
        override fun onStop() {
            if(!released)finish(true,"系统声音授权已结束，已停止录音")
        }
    }
    override fun onBind(intent:Intent?)=null
    @Suppress("DEPRECATION")
    private fun notice(paused:Boolean):Notification {
        val go=PendingIntent.getActivity(this,0,Intent(this, MainActivity::class.java)
            .setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),PendingIntent.FLAG_IMMUTABLE)
        val end=PendingIntent.getService(this,1,Intent(this,CaptureService::class.java)
            .setAction("stop"),PendingIntent.FLAG_IMMUTABLE)
        val builder=if(Build.VERSION.SDK_INT>=26)Notification.Builder(this,CHANNEL) else Notification.Builder(this)
        val source=if(system)"系统声音" else "麦克风"
        return builder.setSmallIcon(R.drawable.ic_status).setContentTitle(if(paused)"精拾 · 已暂停" else "精拾正在聆听 · $source")
            .setContentText("点按查看实时转写与重点").setContentIntent(go).setOngoing(true)
            .setOnlyAlertOnce(true).setVisibility(Notification.VISIBILITY_PRIVATE)
            .addAction(Notification.Action.Builder(null,"结束并保存",end).build()).build()
    }
    @Suppress("DEPRECATION")
    @SuppressLint("MissingPermission","WakelockTimeout")
    override fun onStartCommand(intent:Intent?,flags:Int,id:Int):Int {
        if(intent?.action=="stop"){finish(true);return START_NOT_STICKY}
        if(current!=null || reply==null){stopSelf();return START_NOT_STICKY}
        current=this
        try{
            val token=intent?.getParcelableExtra<Intent>("projection")
            system=token!=null
            if(Build.VERSION.SDK_INT>=26) {
                val channel=NotificationChannel(CHANNEL,"录音状态",NotificationManager.IMPORTANCE_LOW)
                getSystemService(NotificationManager::class.java).createNotificationChannel(channel)
            }
            if(Build.VERSION.SDK_INT>=29) {
                startForeground(STATUS,notice(false),if(system)ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION else ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            }else startForeground(STATUS,notice(false))
            check(sink!=null) { "音频连接未就绪，请重试" }
            if(Build.VERSION.SDK_INT>=29 && token!=null){
                projection=getSystemService(MediaProjectionManager::class.java)
                    .getMediaProjection(Activity.RESULT_OK,token)?:error("系统声音未获授权")
                projection!!.registerCallback(callback,main)
            }
            val rate=16000
            val format=AudioFormat.Builder().setSampleRate(rate)
                .setChannelMask(AudioFormat.CHANNEL_IN_MONO).setEncoding(AudioFormat.ENCODING_PCM_16BIT).build()
            val minBytes=AudioRecord.getMinBufferSize(rate,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT)
            val builder=AudioRecord.Builder().setAudioFormat(format).setBufferSizeInBytes(max(minBytes*4,16000))
            if(Build.VERSION.SDK_INT>=29 && system){
                val capture=AudioPlaybackCaptureConfiguration.Builder(projection!!)
                    .addMatchingUsage(AudioAttributes.USAGE_MEDIA)
                    .addMatchingUsage(AudioAttributes.USAGE_GAME)
                    .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN)
                    .excludeUid(Process.myUid()).build()
                builder.setAudioPlaybackCaptureConfig(capture)
            }else builder.setAudioSource(MediaRecorder.AudioSource.MIC)
            recorder=builder.build()
            check(recorder?.state==AudioRecord.STATE_INITIALIZED) { "音频源不可用，请检查权限和设备" }
            wake=getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,"jingshi:Listening").apply {setReferenceCounted(false)}
            beginReading()
            reply?.success(null)
            reply=null
        }catch(e:Throwable){
            reply?.error("capture",e.localizedMessage?:"录音启动失败",null)
            reply=null
            finish(false)
        }
        return START_NOT_STICKY
    }
    @SuppressLint("WakelockTimeout")
    private fun beginReading(){
        val r=recorder?:error("设备未连接")
        r.startRecording()
        check(r.recordingState==AudioRecord.RECORDSTATE_RECORDING) { "录音无法启动，可能有其他应用独占麦克风" }
        val serial=++generation
        wake?.acquire()
        reading=true
        worker=thread(name="Jingshi capture"){
            val buffer=ByteArray(3200)
            try{
                Process.setThreadPriority(Process.THREAD_PRIORITY_AUDIO)
                while(reading && generation==serial){
                    val n=r.read(buffer,0,buffer.size,AudioRecord.READ_BLOCKING)
                    if(n<0)throw IllegalStateException("音频源中断（$n）")
                    if(n>0){
                        val packet=buffer.copyOf(n)
                        main.post{if(!released && generation==serial)sink?.success(packet)}
                    }
                }
            }catch(e:Throwable){
                main.post{ if(reading && generation==serial)finish(true,e.localizedMessage?:"录音设备断开") }
            }
        }
    }
    private fun stopReading(){
        reading=false
        generation++
        try{recorder?.stop()}catch(_:Exception){}
        worker?.join(350)
        worker=null
        if(wake?.isHeld==true)wake?.release()
    }
    fun setPaused(value:Boolean){
        if(released || value!=reading)return
        if(value)stopReading() else beginReading()
        getSystemService(NotificationManager::class.java).notify(STATUS,notice(value))
    }
    fun finish(notify:Boolean,reason:String=""){
        if(released)return
        released=true
        stopReading()
        recorder?.release()
        recorder=null
        projection?.unregisterCallback(callback)
        projection?.stop()
        projection=null
        current=null
        if(notify)sink?.success(if(reason.isEmpty())"stop" else reason)
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }
    override fun onDestroy(){finish(true);super.onDestroy()}
}
