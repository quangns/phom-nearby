package vn.phomnearby.mobile

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import android.widget.*
import com.google.zxing.BarcodeFormat
import com.journeyapps.barcodescanner.BarcodeEncoder
import com.google.zxing.integration.android.IntentIntegrator
import org.json.JSONArray
import org.json.JSONObject

// Small native test client for the same Swift game/session code. It is not a
// separate implementation of the shuffle protocol.
class MainActivity:Activity(){
    private lateinit var root:LinearLayout
    private lateinit var scroll:ScrollView
    private var session:NativeSession?=null
    private var latest:JSONObject?=null
    private var playerName="Bạn"
    private var topology="Full Mesh"
    private var privateRoom=false
    private var mode=0
    private var selected=mutableListOf<Int>()
    private var step=-1
    private var lastRendered=""
    private var showQr=false
    private var generation=0
    private var pendingOpen: Pair<Boolean,String>?=null
    override fun onCreate(b:Bundle?){
        super.onCreate(b)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        home()
    }
    private fun base(title:String){
        root=LinearLayout(this).apply{orientation=LinearLayout.VERTICAL;setPadding(24,24,24,28);setBackgroundColor(Color.rgb(13,46,42))}
        scroll=ScrollView(this).apply{addView(root)}
        setContentView(scroll)
        text(title,30)
    }
    private fun text(value:String,size:Int=16){
        root.addView(TextView(this).apply{
            text=value;textSize=size.toFloat();setTextColor(Color.rgb(249,240,208));setPadding(0,9,0,9)
        })
    }
    private fun button(label:String, enabled:Boolean=true, action:()->Unit){
        root.addView(Button(this).apply{text=label;isEnabled=enabled;setOnClickListener{action()}})
    }
    private fun check(label:String,checked:Boolean,change:(Boolean)->Unit){
        root.addView(CheckBox(this).apply{text=label;isChecked=checked;setTextColor(Color.WHITE);setOnCheckedChangeListener{_,v->change(v)}})
    }
    private fun edit(value:String,hint:String):EditText=EditText(this).apply{
        setText(value);setHint(hint);setTextColor(Color.WHITE);setHintTextColor(Color.LTGRAY);root.addView(this)
    }
    private fun home(){
        generation++;session?.close();session=null;latest=null;lastRendered="";selected.clear();step=-1;showQr=false
        base("♦ Phỏm Nearby")
        text("Phòng ngoại tuyến • Android client thử nghiệm")
        val name=edit(playerName,"Tên người chơi")
        check("Full Mesh (bỏ chọn để dùng Star)",topology=="Full Mesh"){topology=if(it)"Full Mesh" else "Star"}
        check("Phòng riêng bằng QR",privateRoom){privateRoom=it}
        val modes=Spinner(this).apply{
            adapter=ArrayAdapter(this@MainActivity,android.R.layout.simple_spinner_dropdown_item,listOf("Tự động","Chỉ Wi-Fi LAN","Chỉ BLE"))
            setSelection(mode);root.addView(this)
        }
        button("Tạo phòng"){playerName=name.text.toString();mode=modes.selectedItemPosition;open(true,"")}
        button("Tìm phòng công khai"){playerName=name.text.toString();mode=modes.selectedItemPosition;open(false,"")}
        button("Quét QR"){playerName=name.text.toString();mode=modes.selectedItemPosition;IntentIntegrator(this).setDesiredBarcodeFormats(IntentIntegrator.QR_CODE).setPrompt("Quét mã phòng").initiateScan()}
        val code=edit("","Dán mã phom-v2:")
        button("Tham gia bằng mã"){playerName=name.text.toString();mode=modes.selectedItemPosition;open(false,code.text.toString())}
        button("Cấp quyền kết nối"){requestPermissions(requiredPermissions(),10)}
    }
    private fun requiredPermissions():Array<String>{
        val p=mutableListOf<String>()
        if(Build.VERSION.SDK_INT>=31)p.addAll(listOf(Manifest.permission.BLUETOOTH_SCAN,Manifest.permission.BLUETOOTH_CONNECT,Manifest.permission.BLUETOOTH_ADVERTISE))
        if(Build.VERSION.SDK_INT>=33)p.add(Manifest.permission.NEARBY_WIFI_DEVICES)
        else p.add(Manifest.permission.ACCESS_FINE_LOCATION)
        return p.filter{checkSelfPermission(it)!=PackageManager.PERMISSION_GRANTED}.toTypedArray()
    }
    private fun open(host:Boolean,invite:String, permissionAsked:Boolean=false){
        val missing=requiredPermissions()
        if(missing.isNotEmpty()&&!permissionAsked){pendingOpen=host to invite;requestPermissions(missing,10);return}
        val kinds=when(mode){1->listOf(0);2->listOf(3);else->listOf(0,1,3)}
        val config=JSONObject().put("name",playerName).put("topology",topology).put("private",privateRoom)
            .put("invite",invite).put("host",host).put("radios",JSONArray(kinds))
        generation++;val token=generation
        session?.close()
        base("Đang kết nối…")
        try{
            session=NativeSession(this){obj->runOnUiThread{if(token==generation){latest=obj;render(obj)}}}
            session?.open(config)
        }catch(e:Throwable){text("Không mở được thư viện native: "+e.message);button("Quay lại"){home()}}
    }
    private fun command(action:String,id:Any?=null,ids:List<Int>?=null){
        val c=JSONObject().put("action",action).put("step",step)
        if(id!=null)c.put("id",id)
        if(ids!=null)c.put("ids",JSONArray(ids))
        session?.send(c)
    }
    private fun array(o:JSONObject,key:String):JSONArray=o.optJSONArray(key)?:JSONArray()
    private fun lines(a:JSONArray):String=(0 until a.length()).joinToString(" • "){a.optString(it)}
    private fun render(o:JSONObject,force:Boolean=false){
        val serialized=o.toString()
        if(!force&&lastRendered==serialized)return
        lastRendered=serialized
        val previous=scroll.scrollY
        base("♦ Phỏm Nearby")
        button("Rời phòng"){AlertDialog.Builder(this).setMessage("Rời phòng có thể dừng cả ván.").setPositiveButton("Rời"){_,_->home()}.setNegativeButton("Ở lại",null).show()}
        when(o.optString("screen")){
            "failed"->text(o.optString("message"))
            "lobby"->{
                text(o.optString("topology")+" • "+o.optString("status"),20)
                text("Dấu vân tay của bạn: "+o.optString("fingerprint"))
                text("Người chơi: "+lines(array(o,"members")))
                val invite=o.optString("invite")
                if(invite.isNotEmpty()){
                    button(if(showQr)"Ẩn mã QR" else "Mã QR mời bạn"){showQr=!showQr;render(o,true)}
                    if(showQr){
                        runCatching{BarcodeEncoder().encodeBitmap(invite,BarcodeFormat.QR_CODE,480,480)}.getOrNull()?.let{
                            root.addView(ImageView(this).apply{setImageBitmap(it);adjustViewBounds=true;maxHeight=480})
                        }
                        button("Chia sẻ mã"){startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT,invite),"Mời vào phòng"))}
                        button("Đổi mã"){command("refresh")}
                    }
                }
                val pending=array(o,"pending")
                for(i in 0 until pending.length()){
                    val p=pending.getJSONObject(i);text(p.optString("name")+" • "+p.optString("fingerprint"))
                    button("Chấp nhận"){command("accept",p.optString("id"))}
                    button("Từ chối"){command("reject",p.optString("id"))}
                }
                if(o.optBoolean("host"))button("Bắt đầu",o.optBoolean("canStart")){command("begin")}
                val rooms=array(o,"rooms")
                for(i in 0 until rooms.length()){
                    val r=rooms.getJSONObject(i)
                    button(r.optString("name")+" • "+lines(array(r,"paths"))){command("join",r.optString("id"))}
                }
            }
            "table"->{
                val newStep=o.optInt("step")
                if(step!=newStep){step=newStep;selected.clear()}
                val phase=o.optString("phase");val me=o.optInt("me");val turn=o.optInt("turn")
                val names=array(o,"names")
                text("Vòng "+o.optInt("round")+" • Lượt "+names.optString(turn)+" • Nọc "+o.optInt("remaining"),20)
                val wait=array(o,"waiting");val canAct=(0 until wait.length()).any{wait.optInt(it)==me}
                val metrics=array(o,"metrics");val online=(0 until metrics.length()).all{metrics.getJSONObject(it).optBoolean("ready")}
                if(phase=="confirm"){
                    text("Mã xác nhận: "+o.optString("code"),26);text(lines(names))
                    text("Chỉ xác nhận khi toàn bộ mã và thứ tự tên giống trên các máy.")
                    button("Mã trùng khớp",online&&canAct){command("confirm")}
                }else if(phase=="done"){
                    val rows=array(o,"rows")
                    for(i in 0 until rows.length()){
                        val row=rows.getJSONObject(i)
                        text(names.optString(row.optInt("seat"))+" • "+row.optString("label")+" • "+row.optInt("points")+" điểm")
                        text("Phỏm: "+row.optJSONArray("groups")+" • Rác: "+lines(array(row,"rest")))
                    }
                }else if(phase in listOf("choose","play","draw","finish")){
                    val discards=array(o,"discards");text("Vừa đánh: "+if(discards.length()>0)discards.optString(discards.length()-1) else "—")
                    text("Bài của bạn",20)
                    val hand=array(o,"hand")
                    for(i in 0 until hand.length()){
                        val card=hand.getJSONObject(i);val id=card.optInt("id")
                        button((if(id in selected)"✓ " else "")+card.optString("name"),canAct&&online&&phase in listOf("choose","play")){
                            if(id in selected)selected.remove(id)else{
                                val limit=if(phase=="choose")2 else 1
                                if(selected.size>=limit)selected.removeAt(0);selected.add(id)
                            };render(o,true)
                        }
                    }
                    if(me==turn&&phase=="choose"){
                        button("Bốc nọc",online&&canAct){command("draw")}
                        button("Ăn bài",online&&canAct&&selected.size==2){command("eat",ids=selected.toList())}
                    }else if(me==turn&&phase=="play"){
                        button("Đánh bài",online&&canAct&&selected.size==1){command("discard",selected.first())}
                        val wins=array(o,"winning")
                        val canWin=selected.size==1&&(0 until wins.length()).any{wins.optInt(it)==selected.first()}
                        button("Đánh và ù",online&&canAct&&canWin){command("win",selected.first())}
                    }else text("Đang chờ xử lý…")
                    val ms=o.optInt("drawMS",-1);if(ms>=0)text("Bốc: $ms ms")
                }else text("Đang xáo / chia bài…")
            }
        }
        val metrics=array(o,"metrics")
        for(i in 0 until metrics.length()){
            val p=metrics.getJSONObject(i)
            text(p.optString("name")+" • "+p.optString("path")+" • RTT "+p.optInt("rtt")+" ms • gửi lại "+p.optInt("resends"))
        }
        scroll.post{scroll.scrollTo(0,previous)}
    }
    override fun onRequestPermissionsResult(requestCode:Int,permissions:Array<out String>,grantResults:IntArray) {
        super.onRequestPermissionsResult(requestCode,permissions,grantResults)
        if(requestCode==10)pendingOpen?.let{pendingOpen=null;open(it.first,it.second,true)}
    }
    @Deprecated("Activity result API")
    override fun onActivityResult(requestCode:Int,resultCode:Int,data:Intent?){
        val result=IntentIntegrator.parseActivityResult(requestCode,resultCode,data)
        if(result!=null){result.contents?.let{open(false,it)}}else super.onActivityResult(requestCode,resultCode,data)
    }
    override fun onDestroy(){generation++;session?.close();super.onDestroy()}
}
