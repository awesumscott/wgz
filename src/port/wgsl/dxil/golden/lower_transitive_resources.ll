; entry cs (compute)
%struct.RWByteAddressBuffer = type { i32 }
%cbuffer.u = type { [1 x <4 x i32>] }
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%struct.SamplerState = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.f32 = type { float, float, float, float }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }

define void @cs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 3, i32 0, i32 1, i1 false)
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 0, i1 false)
  %3 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 1, i1 false)
  %4 = call i32 @dx.op.threadId.i32(i32 93, i32 0)
  %5 = call i32 @dx.op.threadId.i32(i32 93, i32 1)
  %6 = call i32 @dx.op.threadId.i32(i32 93, i32 2)
  %7 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)
  %8 = extractvalue %dx.types.CBufRet.f32 %7, 0
  %9 = extractvalue %dx.types.CBufRet.f32 %7, 1
  %10 = extractvalue %dx.types.CBufRet.f32 %7, 2
  %11 = extractvalue %dx.types.CBufRet.f32 %7, 3
  %12 = call %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32 62, %dx.types.Handle %2, %dx.types.Handle %1, float %8, float %9, float undef, float undef, i32 0, i32 0, i32 undef, float 0)
  %13 = extractvalue %dx.types.ResRet.f32 %12, 0
  %14 = extractvalue %dx.types.ResRet.f32 %12, 1
  %15 = extractvalue %dx.types.ResRet.f32 %12, 2
  %16 = extractvalue %dx.types.ResRet.f32 %12, 3
  %17 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)
  %18 = extractvalue %dx.types.CBufRet.f32 %17, 3
  %19 = fadd float %13, %18
  %20 = mul i32 %4, 4
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %3, i32 %20, i32 undef, float %19, float undef, float undef, float undef, i8 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.threadId.i32(i32, i32) #1
declare %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32, %dx.types.Handle, i32) #0
declare %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32, %dx.types.Handle, %dx.types.Handle, float, float, float, float, i32, i32, i32, float) #0
declare void @dx.op.bufferStore.f32(i32, %dx.types.Handle, i32, i32, float, float, float, float, i8) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!30}
!dx.entryPoints = !{!36}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %cbuffer.u* undef
!10 = !"u"
!11 = i32 16
!12 = !{!1, !9, !10, !1, !1, !0, !11, null}
!13 = %struct.SamplerState* undef
!14 = !"s"
!15 = !{!1, !13, !14, !0, !0, !0, !1, null}
!16 = %"class.Texture2D<vector<float, 4> >"* undef
!17 = !"t"
!18 = i32 9
!19 = !{!1, !18}
!20 = i32 2
!21 = !{!1, !16, !17, !0, !1, !0, !20, !1, !19}
!22 = %struct.RWByteAddressBuffer* undef
!23 = !"out"
!24 = i32 11
!25 = !{!1, !22, !23, !1, !0, !0, !24, !8, !8, !8, null}
!26 = !{!21}
!27 = !{!25}
!28 = !{!12}
!29 = !{!15}
!30 = !{!26, !27, !28, !29}
!31 = i64 16
!32 = i32 4
!33 = !{!32, !20, !0}
!34 = !{!1, !31, !32, !33}
!35 = void ()* @cs
!36 = !{!35, !5, null, !30, !34}
; entry fs (fragment)
%cbuffer.u = type { [1 x <4 x i32>] }
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%struct.SamplerState = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }
%dx.types.CBufRet.f32 = type { float, float, float, float }

define void @fs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 3, i32 0, i32 1, i1 false)
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 0, i1 false)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %6 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %7 = fdiv float 1, %6
  %8 = call %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32 62, %dx.types.Handle %2, %dx.types.Handle %1, float %3, float %4, float undef, float undef, i32 0, i32 0, i32 undef, float 0)
  %9 = extractvalue %dx.types.ResRet.f32 %8, 0
  %10 = extractvalue %dx.types.ResRet.f32 %8, 1
  %11 = extractvalue %dx.types.ResRet.f32 %8, 2
  %12 = extractvalue %dx.types.ResRet.f32 %8, 3
  %13 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)
  %14 = extractvalue %dx.types.CBufRet.f32 %13, 0
  %15 = extractvalue %dx.types.CBufRet.f32 %13, 1
  %16 = extractvalue %dx.types.CBufRet.f32 %13, 2
  %17 = extractvalue %dx.types.CBufRet.f32 %13, 3
  %18 = fadd float %9, %14
  %19 = fadd float %10, %15
  %20 = fadd float %11, %16
  %21 = fadd float %12, %17
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %18)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %19)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %20)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %21)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #1
declare %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32, %dx.types.Handle, %dx.types.Handle, float, float, float, float, i32, i32, i32, float) #0
declare %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32, %dx.types.Handle, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!25}
!dx.entryPoints = !{!44}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %cbuffer.u* undef
!10 = !"u"
!11 = i32 16
!12 = !{!1, !9, !10, !1, !1, !0, !11, null}
!13 = %struct.SamplerState* undef
!14 = !"s"
!15 = !{!1, !13, !14, !0, !0, !0, !1, null}
!16 = %"class.Texture2D<vector<float, 4> >"* undef
!17 = !"t"
!18 = i32 9
!19 = !{!1, !18}
!20 = i32 2
!21 = !{!1, !16, !17, !0, !1, !0, !20, !1, !19}
!22 = !{!21}
!23 = !{!12}
!24 = !{!15}
!25 = !{!22, null, !23, !24}
!26 = i32 3
!27 = i32 15
!28 = !{!26, !27}
!29 = !"SV_Position"
!30 = i8 9
!31 = i8 3
!32 = !{!1}
!33 = i8 4
!34 = i8 0
!35 = !{!1, !29, !30, !31, !32, !33, !0, !33, !1, !34, !28}
!36 = !{!35}
!37 = !"SV_Target"
!38 = i8 16
!39 = !{!1, !37, !30, !38, !32, !34, !0, !33, !1, !34, !28}
!40 = !{!39}
!41 = !{!36, !40, null}
!42 = void ()* @fs
!43 = !"fs"
!44 = !{!42, !43, !41, !25, null}
