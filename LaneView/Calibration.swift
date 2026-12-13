import SwiftUI
import UIKit

struct CalibrationView:View {
    @Environment(\.dismiss) private var dismiss
    @State private var sample:RoadFrame
    @State private var marks:[GroundMark]=[]
    @State private var distance=""
    @State private var setback=""
    @State private var tapped:CGPoint?
    @State private var parked=false
    @State private var error=""
    let onSave:(RangeProfile)->Void
    init(sample:RoadFrame,onSave:@escaping(RangeProfile)->Void){_sample=State(initialValue:sample);self.onSave=onSave}
    private func number(_ text:String)->Double? {Double(text.trimmingCharacters(in:.whitespacesAndNewlines).replacingOccurrences(of:",",with:"."))}
    var body:some View {
        Form {
            Section("Honda City RS · Hiệu chuẩn tại chỗ") {
                Text("Xe đỗ trên nền phẳng, camera cố định. Đặt ba dấu trên mặt đường theo đường tâm xe, đo khoảng cách từ mép cản trước đến từng dấu. Ví dụ 5, 10 và 20 m. Không đứng hoặc đặt vật trên đường đang lưu thông.").font(.footnote)
                Toggle("Xe đang đỗ, đã đo bằng thước",isOn:$parked)
                TextField("Camera đến cản trước (m)",text:$setback).keyboardType(.decimalPad)
                Text("Đo khoảng ngang từ hình chiếu camera xuống đất đến mép cản trước. Không lấy chiều dài toàn xe thay cho số đo này.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Ảnh thật đã chụp") {
                GeometryReader {geo in
                    let w=geo.size.width,h=geo.size.height
                    ZStack {
                        Image(decorative:sample.image,scale:1,orientation:.up).resizable().frame(width:w,height:h)
                        ForEach(marks.indices,id:\.self){i in
                            let m=marks[i]
                            Circle().strokeBorder(.mint,lineWidth:2).frame(width:18,height:18).position(x:m.x*w,y:m.y*h)
                            Text(String(format:"%.1f m",m.metres)).font(.caption2.bold()).padding(3).background(.black.opacity(0.75)).position(x:min(w-24,m.x*w+28),y:m.y*h)
                        }
                        if let t=tapped {Circle().strokeBorder(.yellow,lineWidth:2).frame(width:18,height:18).position(x:t.x*w,y:t.y*h)}
                    }.clipped().contentShape(Rectangle()).gesture(SpatialTapGesture().onEnded{v in guard w>0,h>0,marks.count<3 else{return};tapped=CGPoint(x:max(0,min(1,v.location.x/w)),y:max(0,min(1,v.location.y/h)))})
                }.aspectRatio(sample.aspect,contentMode:.fit)
                Text("Chạm đúng điểm tiếp xúc trên mặt đường, nhập số đo rồi thêm mốc. \(marks.count)/3").font(.caption)
                TextField("Cự ly từ cản trước (m)",text:$distance).keyboardType(.decimalPad)
                Button("Thêm mốc"){guard let t=tapped,let d=number(distance),d.isFinite,(2...80).contains(d),marks.count<3 else{error="Chọn điểm và nhập cự ly từ 2 đến 80 m.";return};marks.append(GroundMark(x:t.x,y:t.y,metres:d));distance="";tapped=nil;error=""}.disabled(marks.count>=3 || tapped==nil || !parked)
                Button("Làm lại",role:.destructive){marks=[];tapped=nil;error=""}
            }
            Section("Kiểm tra và lưu") {
                if !error.isEmpty {Text(error).font(.footnote).foregroundStyle(.orange)}
                Button("Kiểm tra hiệu chuẩn"){guard let offset=number(setback),let profile=RangeProfile.fit(marks,setback:offset,aspect:sample.aspect,orientation:sample.orientation) else{error="Mốc không hợp lệ hoặc sai số mốc giữa quá lớn. Đo lại trên nền phẳng, đúng tâm xe.";return};onSave(profile);dismiss()}.disabled(!parked || marks.count != 3)
                Text("Mốc giữa kiểm tra mô hình phối cảnh. Chỉ nội suy trong phạm vi đã đo, gần tâm và khi biên làn đủ thẳng. App không tự xác định được đường dốc, thay đổi góc lắp hoặc điểm chạm bị che; không sử dụng số đo trong các tình huống đó. Cần kiểm chứng thêm bằng thước trước khi sử dụng. Không phải hệ thống an toàn đã được chứng nhận.").font(.footnote).foregroundStyle(.secondary)
            }
        }.navigationTitle("Hiệu chuẩn cự ly").navigationBarTitleDisplayMode(.inline)
    }
}
