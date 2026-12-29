package app.jingshi.jingshi

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import java.io.File
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.roundToInt

/** Decode the first normal audio track. No video decoding or network access. */
object MediaImport {
    fun decode(source:String,dest:File,cancelled:AtomicBoolean) {
        require(File(source).isFile) {"请选择本地音视频文件"}
        val extractor=MediaExtractor()
        var codec:MediaCodec?=null
        try{
            extractor.setDataSource(source)
            val track=(0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/")==true
            } ?: error("文件中没有可读取的音轨")
            extractor.selectTrack(track)
            val format=extractor.getTrackFormat(track)
            val mime=format.getString(MediaFormat.KEY_MIME)?:error("未知音频格式")
            if(format.containsKey(MediaFormat.KEY_DURATION)) {
                val seconds=format.getLong(MediaFormat.KEY_DURATION)/1000000
                require(seconds*64000+50331648 < dest.parentFile!!.usableSpace) { "剩余空间不足，无法转换这段录音" }
            }
            dest.outputStream().buffered(65536).use { output ->
                val pcm=Resampler(output)
                if(mime=="audio/raw") {
                    pcm.configure(format)
                    val buf=ByteBuffer.allocateDirect(2*1024*1024)
                    while(!cancelled.get()){
                        buf.clear()
                        val n=extractor.readSampleData(buf,0)
                        if(n<0)break
                        buf.position(0); buf.limit(n)
                        pcm.write(buf)
                        if(!extractor.advance())break
                    }
                } else {
                    val decoder=MediaCodec.createDecoderByType(mime)
                    codec=decoder
                    decoder.configure(format,null,null,0)
                    decoder.start()
                    val info=MediaCodec.BufferInfo()
                    var eos=false
                    var busy=0
                    while(!cancelled.get()){
                        if(!eos){
                            val index=decoder.dequeueInputBuffer(6000)
                            if(index>=0){
                                val packet=decoder.getInputBuffer(index)!!
                                val size=extractor.readSampleData(packet,0)
                                if(size<0){
                                    eos=true
                                    decoder.queueInputBuffer(index,0,0,0,MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                }else{
                                    check(extractor.sampleFlags and MediaExtractor.SAMPLE_FLAG_ENCRYPTED==0){"不支持受保护的媒体文件"}
                                    decoder.queueInputBuffer(index,0,size,extractor.sampleTime,0)
                                    extractor.advance()
                                }
                                busy=0
                            }
                        }
                        val i=decoder.dequeueOutputBuffer(info,6000)
                        if(i==MediaCodec.INFO_OUTPUT_FORMAT_CHANGED)pcm.configure(decoder.outputFormat)
                        if(i>=0){
                            busy=0
                            if(info.size>0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG==0){
                                if(!pcm.ready)pcm.configure(decoder.outputFormat)
                                val buf=decoder.getOutputBuffer(i)!!
                                buf.position(info.offset);buf.limit(info.offset+info.size)
                                pcm.write(buf)
                            }
                            decoder.releaseOutputBuffer(i,false)
                            if(info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM!=0)break
                        }
                        check(++busy<1500){"音轨长时间没有响应，请尝试其他格式"}
                    }
                }
            }
            check(!cancelled.get()){"已取消导入"}
            require(dest.length()>0){"没有解码到音频"}
        }finally{
            try{codec?.release()}finally{extractor.release()}
        }
    }

    /** Integrate the signal over each output sample interval. Fractional
     * weights persist across packet boundaries, including 44.1 kHz input. */
    private class Resampler(val out:OutputStream){
        var rate=0
        var channels=0
        var encoding=0
        var used=0
        var sum=0.0
        val ready get()=rate>0
        fun configure(f:MediaFormat){
            rate=f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            channels=f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            encoding=if(f.containsKey(MediaFormat.KEY_PCM_ENCODING)) f.getInteger(MediaFormat.KEY_PCM_ENCODING) else AudioFormat.ENCODING_PCM_16BIT
            require(rate in 4000..384000 && channels in 1..32){"此音轨的采样率或声道数不受支持"}
            require(encoding in listOf(2,3,4,21,22)){"不支持该 PCM 编码"}
            used=0;sum=0.0
        }
        fun write(buf:ByteBuffer){
            buf.order(ByteOrder.LITTLE_ENDIAN)
            val stride=channels*when(encoding){2->2;3->1;21->3;else->4}
            while(buf.remaining()>=stride){
                var sample=0
                repeat(channels){
                    sample+=when(encoding){
                        2->buf.short.toInt()
                        3->((buf.get().toInt() and 255)-128)*256
                        4->(buf.float.coerceIn(-1f,1f)*32767).toInt()
                        21->{buf.get();buf.short.toInt()}
                        else->buf.int shr 16
                    }
                }
                val mono=sample.toDouble()/channels
                var left=16000
                while(left>0){
                    val n=minOf(left,rate-used)
                    sum+=mono*n
                    used+=n
                    left-=n
                    if(used==rate){
                        val v=(sum/rate).roundToInt().coerceIn(-32768,32767)
                        out.write(v and 255);out.write(v shr 8 and 255)
                        used=0;sum=0.0
                    }
                }
            }
        }
    }
}
