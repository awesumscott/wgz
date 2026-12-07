; entry fs (fragment)
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%struct.SamplerState = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }
%dx.types.Dimensions = type { i32, i32, i32, i32 }

define void @fs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 3, i32 0, i32 1, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 0, i1 false)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %4 = call %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32 62, %dx.types.Handle %1, %dx.types.Handle %0, float %2, float %3, float undef, float undef, i32 0, i32 0, i32 undef, float 0)
  %5 = extractvalue %dx.types.ResRet.f32 %4, 0
  %6 = extractvalue %dx.types.ResRet.f32 %4, 1
  %7 = extractvalue %dx.types.ResRet.f32 %4, 2
  %8 = extractvalue %dx.types.ResRet.f32 %4, 3
  %9 = call %dx.types.Dimensions @dx.op.getDimensions(i32 72, %dx.types.Handle %1, i32 0)
  %10 = extractvalue %dx.types.Dimensions %9, 0
  %11 = extractvalue %dx.types.Dimensions %9, 1
  %12 = uitofp i32 %10 to float
  %13 = uitofp i32 %11 to float
  %14 = fadd float %5, %12
  %15 = fadd float %6, %13
  %16 = fadd float %7, 0
  %17 = fadd float %8, 0
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %14)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %16)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %17)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #1
declare %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32, %dx.types.Handle, %dx.types.Handle, float, float, float, float, i32, i32, i32, float) #0
declare %dx.types.Dimensions @dx.op.getDimensions(i32, %dx.types.Handle, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!20}
!dx.entryPoints = !{!40}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %struct.SamplerState* undef
!10 = !"s"
!11 = !{!1, !9, !10, !1, !0, !0, !1, null}
!12 = %"class.Texture2D<vector<float, 4> >"* undef
!13 = !"t"
!14 = i32 9
!15 = !{!1, !14}
!16 = i32 2
!17 = !{!1, !12, !13, !1, !1, !0, !16, !1, !15}
!18 = !{!17}
!19 = !{!11}
!20 = !{!18, null, null, !19}
!21 = i32 3
!22 = !{!21, !21}
!23 = !"LOC"
!24 = i8 9
!25 = i8 0
!26 = !{!1}
!27 = i8 2
!28 = !{!1, !23, !24, !25, !26, !27, !0, !27, !0, !25, !22}
!29 = !{!28}
!30 = i32 15
!31 = !{!21, !30}
!32 = !"SV_Target"
!33 = i8 16
!34 = i8 4
!35 = !{!1, !32, !24, !33, !26, !25, !0, !34, !1, !25, !31}
!36 = !{!35}
!37 = !{!29, !36, null}
!38 = void ()* @fs
!39 = !"fs"
!40 = !{!38, !39, !37, !20, null}
