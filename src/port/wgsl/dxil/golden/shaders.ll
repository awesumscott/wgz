=== shader acid_compute ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.i32 = type { i32, i32, i32, i32, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.threadId.i32(i32 93, i32 0)
  %2 = call i32 @dx.op.threadId.i32(i32 93, i32 1)
  %3 = call i32 @dx.op.threadId.i32(i32 93, i32 2)
  %4 = mul i32 %1, 4
  %5 = call %dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32 68, %dx.types.Handle %0, i32 %4, i32 undef)
  %6 = extractvalue %dx.types.ResRet.i32 %5, 0
  %7 = mul i32 %6, 2
  %8 = mul i32 %1, 4
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 %8, i32 undef, i32 %7, i32 undef, i32 undef, i32 undef, i8 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.threadId.i32(i32, i32) #1
declare %dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32, %dx.types.Handle, i32, i32) #0
declare void @dx.op.bufferStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i8) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %struct.RWByteAddressBuffer* undef
!10 = !"data"
!11 = i32 11
!12 = !{!1, !9, !10, !1, !1, !0, !11, !8, !8, !8, null}
!13 = !{!12}
!14 = !{null, !13, null, null}
!15 = i64 16
!16 = i32 4
!17 = i32 64
!18 = !{!17, !0, !0}
!19 = !{!1, !15, !16, !18}
!20 = void ()* @main
!21 = !"main"
!22 = !{!20, !21, null, !14, !19}
=== shader acid_r8_storage ===
; entry main (compute)
%"class.RWTexture2D<float>" = type { float }
%dx.types.Handle = type { i8* }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.threadId.i32(i32 93, i32 0)
  %2 = call i32 @dx.op.threadId.i32(i32 93, i32 1)
  %3 = call i32 @dx.op.threadId.i32(i32 93, i32 2)
  %4 = mul i32 %1, 31
  %5 = mul i32 %2, 17
  %6 = add i32 %4, %5
  %7 = urem i32 %6, 256
  %8 = uitofp i32 %7 to float
  %9 = fdiv float %8, 255
  call void @dx.op.textureStore.f32(i32 67, %dx.types.Handle %0, i32 %1, i32 %2, i32 undef, float %9, float 0, float 0, float 0, i8 15)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.threadId.i32(i32, i32) #1
declare void @dx.op.textureStore.f32(i32, %dx.types.Handle, i32, i32, i32, float, float, float, float, i8) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!16}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %"class.RWTexture2D<float>"* undef
!10 = !"out"
!11 = i32 9
!12 = !{!1, !11}
!13 = i32 2
!14 = !{!1, !9, !10, !1, !1, !0, !13, !8, !8, !8, !12}
!15 = !{!14}
!16 = !{null, !15, null, null}
!17 = i32 4
!18 = !{!17, !17, !0}
!19 = !{!17, !18}
!20 = void ()* @main
!21 = !"main"
!22 = !{!20, !21, null, !16, !19}
=== shader timing_busy ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.threadId.i32(i32 93, i32 0)
  %2 = call i32 @dx.op.threadId.i32(i32 93, i32 1)
  %3 = call i32 @dx.op.threadId.i32(i32 93, i32 2)
  br label bb1
bb1:
  %4 = phi i32 [ 0, bb0 ], [ %10, bb4 ]
  %5 = phi i32 [ %1, bb0 ], [ %9, bb4 ]
  %6 = icmp ult i32 %4, 256
  %7 = xor i1 %6, true
  br i1 %7, label bb2, label bb3
bb2:
  br label bb5
bb3:
  %8 = mul i32 %5, 1664525
  %9 = add i32 %8, 1013904223
  br label bb4
bb4:
  %10 = add i32 %4, 1
  br label bb1
bb5:
  %11 = mul i32 %1, 4
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 %11, i32 undef, i32 %5, i32 undef, i32 undef, i32 undef, i8 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.threadId.i32(i32, i32) #1
declare void @dx.op.bufferStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i8) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %struct.RWByteAddressBuffer* undef
!10 = !"data"
!11 = i32 11
!12 = !{!1, !9, !10, !1, !1, !0, !11, !8, !8, !8, null}
!13 = !{!12}
!14 = !{null, !13, null, null}
!15 = i64 16
!16 = i32 4
!17 = i32 64
!18 = !{!17, !0, !0}
!19 = !{!1, !15, !16, !18}
!20 = void ()* @main
!21 = !"main"
!22 = !{!20, !21, null, !14, !19}
=== shader acid_depth_near ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %1, i32 0)
  %4 = extractvalue %dx.types.CBufRet.i32 %3, 0
  %5 = add i32 %2, %4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 3, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 3, float* %11, align 4
  %12 = call i32 @dx.op.binary.i32(i32 40, i32 %5, i32 2)
  %13 = mul i32 %12, 2
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  %16 = mul i32 %12, 2
  %17 = add i32 %16, 1
  %18 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %17
  %19 = load float, float* %18, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %19)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!34}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !{!22}
!24 = i32 15
!25 = !{!15, !24}
!26 = !"SV_Position"
!27 = i8 9
!28 = i8 3
!29 = i8 4
!30 = !{!1, !26, !27, !28, !20, !29, !0, !29, !1, !21, !25}
!31 = !{!30}
!32 = !{!23, !31, null}
!33 = void ()* @vs
!34 = !{!33, !5, !32, !14, null}
; entry vs2 (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs2() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = alloca [6 x float], align 4
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %3 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %4 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %2, i32 0)
  %5 = extractvalue %dx.types.CBufRet.i32 %4, 0
  %6 = add i32 %3, %5
  %7 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %8 = extractvalue %dx.types.CBufRet.i32 %4, 1
  %9 = add i32 %7, %8
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float 0.9, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %11, align 4
  %12 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float -1, float* %12, align 4
  %13 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float 0.9, float* %13, align 4
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %14, align 4
  %15 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float -1, float* %15, align 4
  %16 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 0
  store float -1, float* %16, align 4
  %17 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 1
  store float -1, float* %17, align 4
  %18 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 2
  store float 3, float* %18, align 4
  %19 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 3
  store float -1, float* %19, align 4
  %20 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 4
  store float -1, float* %20, align 4
  %21 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 5
  store float 3, float* %21, align 4
  %22 = icmp eq i32 %9, 0
  br i1 %22, label bb1, label bb2
bb1:
  %23 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %24 = mul i32 %23, 2
  %25 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %24
  %26 = load float, float* %25, align 4
  %27 = mul i32 %23, 2
  %28 = add i32 %27, 1
  %29 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %28
  %30 = load float, float* %29, align 4
  br label bb3
bb2:
  %31 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %32 = mul i32 %31, 2
  %33 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %32
  %34 = load float, float* %33, align 4
  %35 = mul i32 %31, 2
  %36 = add i32 %35, 1
  %37 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %36
  %38 = load float, float* %37, align 4
  br label bb3
bb3:
  %39 = phi float [ %26, bb1 ], [ %34, bb2 ]
  %40 = phi float [ %30, bb1 ], [ %38, bb2 ]
  %41 = phi float [ 0.3, bb1 ], [ 0.7, bb2 ]
  %42 = phi float [ 1, bb1 ], [ 0, bb2 ]
  %43 = phi float [ 0, bb1 ], [ 1, bb2 ]
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %39)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %40)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %41)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %42)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %43)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!40}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !"SV_InstanceID"
!24 = i8 2
!25 = !{!0, !23, !18, !24, !20, !21, !0, !19, !0, !21, !16}
!26 = !{!22, !25}
!27 = i32 15
!28 = !{!15, !27}
!29 = !"SV_Position"
!30 = i8 9
!31 = i8 3
!32 = i8 4
!33 = !{!1, !29, !30, !31, !20, !32, !0, !32, !1, !21, !28}
!34 = !"LOC"
!35 = !{!0, !34, !30, !21, !20, !24, !0, !32, !0, !21, !28}
!36 = !{!33, !35}
!37 = !{!26, !36, null}
!38 = void ()* @vs2
!39 = !"vs2"
!40 = !{!38, !39, !37, !14, null}
; entry fs2 (fragment)
define void @fs2() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %6 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %7 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 2, i32 undef)
  %8 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 3, i32 undef)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %7)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %8)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!29}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = i32 15
!10 = !{!8, !9}
!11 = !"SV_Position"
!12 = i8 9
!13 = i8 3
!14 = !{!1}
!15 = i8 4
!16 = i8 0
!17 = !{!1, !11, !12, !13, !14, !15, !0, !15, !1, !16, !10}
!18 = !"LOC"
!19 = i8 2
!20 = !{!0, !18, !12, !16, !14, !19, !0, !15, !0, !16, !10}
!21 = !{!17, !20}
!22 = !"SV_Target"
!23 = i8 16
!24 = !{!1, !22, !12, !23, !14, !16, !0, !15, !1, !16, !10}
!25 = !{!24}
!26 = !{!21, !25, null}
!27 = void ()* @fs2
!28 = !"fs2"
!29 = !{!27, !28, !26, null, null}
=== shader acid_depth_far ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %1, i32 0)
  %4 = extractvalue %dx.types.CBufRet.i32 %3, 0
  %5 = add i32 %2, %4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 3, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 3, float* %11, align 4
  %12 = call i32 @dx.op.binary.i32(i32 40, i32 %5, i32 2)
  %13 = mul i32 %12, 2
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  %16 = mul i32 %12, 2
  %17 = add i32 %16, 1
  %18 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %17
  %19 = load float, float* %18, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %19)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!34}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !{!22}
!24 = i32 15
!25 = !{!15, !24}
!26 = !"SV_Position"
!27 = i8 9
!28 = i8 3
!29 = i8 4
!30 = !{!1, !26, !27, !28, !20, !29, !0, !29, !1, !21, !25}
!31 = !{!30}
!32 = !{!23, !31, null}
!33 = void ()* @vs
!34 = !{!33, !5, !32, !14, null}
; entry vs2 (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs2() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = alloca [6 x float], align 4
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %3 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %4 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %2, i32 0)
  %5 = extractvalue %dx.types.CBufRet.i32 %4, 0
  %6 = add i32 %3, %5
  %7 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %8 = extractvalue %dx.types.CBufRet.i32 %4, 1
  %9 = add i32 %7, %8
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float 0.9, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %11, align 4
  %12 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float -1, float* %12, align 4
  %13 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float 0.9, float* %13, align 4
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %14, align 4
  %15 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float -1, float* %15, align 4
  %16 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 0
  store float -1, float* %16, align 4
  %17 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 1
  store float -1, float* %17, align 4
  %18 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 2
  store float 3, float* %18, align 4
  %19 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 3
  store float -1, float* %19, align 4
  %20 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 4
  store float -1, float* %20, align 4
  %21 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 5
  store float 3, float* %21, align 4
  %22 = icmp eq i32 %9, 0
  br i1 %22, label bb1, label bb2
bb1:
  %23 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %24 = mul i32 %23, 2
  %25 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %24
  %26 = load float, float* %25, align 4
  %27 = mul i32 %23, 2
  %28 = add i32 %27, 1
  %29 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %28
  %30 = load float, float* %29, align 4
  br label bb3
bb2:
  %31 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %32 = mul i32 %31, 2
  %33 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %32
  %34 = load float, float* %33, align 4
  %35 = mul i32 %31, 2
  %36 = add i32 %35, 1
  %37 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %36
  %38 = load float, float* %37, align 4
  br label bb3
bb3:
  %39 = phi float [ %26, bb1 ], [ %34, bb2 ]
  %40 = phi float [ %30, bb1 ], [ %38, bb2 ]
  %41 = phi float [ 0.7, bb1 ], [ 0.3, bb2 ]
  %42 = phi float [ 1, bb1 ], [ 0, bb2 ]
  %43 = phi float [ 0, bb1 ], [ 1, bb2 ]
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %39)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %40)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %41)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %42)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %43)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!40}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !"SV_InstanceID"
!24 = i8 2
!25 = !{!0, !23, !18, !24, !20, !21, !0, !19, !0, !21, !16}
!26 = !{!22, !25}
!27 = i32 15
!28 = !{!15, !27}
!29 = !"SV_Position"
!30 = i8 9
!31 = i8 3
!32 = i8 4
!33 = !{!1, !29, !30, !31, !20, !32, !0, !32, !1, !21, !28}
!34 = !"LOC"
!35 = !{!0, !34, !30, !21, !20, !24, !0, !32, !0, !21, !28}
!36 = !{!33, !35}
!37 = !{!26, !36, null}
!38 = void ()* @vs2
!39 = !"vs2"
!40 = !{!38, !39, !37, !14, null}
; entry fs2 (fragment)
define void @fs2() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %6 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %7 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 2, i32 undef)
  %8 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 3, i32 undef)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %7)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %8)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!29}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = i32 15
!10 = !{!8, !9}
!11 = !"SV_Position"
!12 = i8 9
!13 = i8 3
!14 = !{!1}
!15 = i8 4
!16 = i8 0
!17 = !{!1, !11, !12, !13, !14, !15, !0, !15, !1, !16, !10}
!18 = !"LOC"
!19 = i8 2
!20 = !{!0, !18, !12, !16, !14, !19, !0, !15, !0, !16, !10}
!21 = !{!17, !20}
!22 = !"SV_Target"
!23 = i8 16
!24 = !{!1, !22, !12, !23, !14, !16, !0, !15, !1, !16, !10}
!25 = !{!24}
!26 = !{!21, !25, null}
!27 = void ()* @fs2
!28 = !"fs2"
!29 = !{!27, !28, !26, null, null}
=== shader acid_stencil ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %1, i32 0)
  %4 = extractvalue %dx.types.CBufRet.i32 %3, 0
  %5 = add i32 %2, %4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 3, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 3, float* %11, align 4
  %12 = call i32 @dx.op.binary.i32(i32 40, i32 %5, i32 2)
  %13 = mul i32 %12, 2
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  %16 = mul i32 %12, 2
  %17 = add i32 %16, 1
  %18 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %17
  %19 = load float, float* %18, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %19)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!34}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !{!22}
!24 = i32 15
!25 = !{!15, !24}
!26 = !"SV_Position"
!27 = i8 9
!28 = i8 3
!29 = i8 4
!30 = !{!1, !26, !27, !28, !20, !29, !0, !29, !1, !21, !25}
!31 = !{!30}
!32 = !{!23, !31, null}
!33 = void ()* @vs
!34 = !{!33, !5, !32, !14, null}
; entry vs2 (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs2() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = alloca [6 x float], align 4
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %3 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %4 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %2, i32 0)
  %5 = extractvalue %dx.types.CBufRet.i32 %4, 0
  %6 = add i32 %3, %5
  %7 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %8 = extractvalue %dx.types.CBufRet.i32 %4, 1
  %9 = add i32 %7, %8
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float 0.9, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %11, align 4
  %12 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float -1, float* %12, align 4
  %13 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float 0.9, float* %13, align 4
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %14, align 4
  %15 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float -1, float* %15, align 4
  %16 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 0
  store float -1, float* %16, align 4
  %17 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 1
  store float -1, float* %17, align 4
  %18 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 2
  store float 3, float* %18, align 4
  %19 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 3
  store float -1, float* %19, align 4
  %20 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 4
  store float -1, float* %20, align 4
  %21 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 5
  store float 3, float* %21, align 4
  %22 = icmp eq i32 %9, 0
  br i1 %22, label bb1, label bb2
bb1:
  %23 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %24 = mul i32 %23, 2
  %25 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %24
  %26 = load float, float* %25, align 4
  %27 = mul i32 %23, 2
  %28 = add i32 %27, 1
  %29 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %28
  %30 = load float, float* %29, align 4
  br label bb3
bb2:
  %31 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %32 = mul i32 %31, 2
  %33 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %32
  %34 = load float, float* %33, align 4
  %35 = mul i32 %31, 2
  %36 = add i32 %35, 1
  %37 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %36
  %38 = load float, float* %37, align 4
  br label bb3
bb3:
  %39 = phi float [ %26, bb1 ], [ %34, bb2 ]
  %40 = phi float [ %30, bb1 ], [ %38, bb2 ]
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %39)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %40)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0.5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!38}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !"SV_InstanceID"
!24 = i8 2
!25 = !{!0, !23, !18, !24, !20, !21, !0, !19, !0, !21, !16}
!26 = !{!22, !25}
!27 = i32 15
!28 = !{!15, !27}
!29 = !"SV_Position"
!30 = i8 9
!31 = i8 3
!32 = i8 4
!33 = !{!1, !29, !30, !31, !20, !32, !0, !32, !1, !21, !28}
!34 = !{!33}
!35 = !{!26, !34, null}
!36 = void ()* @vs2
!37 = !"vs2"
!38 = !{!36, !37, !35, !14, null}
; entry fs (fragment)
define void @fs() {
bb0:
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #0

attributes #0 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = i32 15
!10 = !{!8, !9}
!11 = !"SV_Target"
!12 = i8 9
!13 = i8 16
!14 = !{!1}
!15 = i8 0
!16 = i8 4
!17 = !{!1, !11, !12, !13, !14, !15, !0, !16, !1, !15, !10}
!18 = !{!17}
!19 = !{null, !18, null}
!20 = void ()* @fs
!21 = !"fs"
!22 = !{!20, !21, !19, null, null}
=== shader acid_flat ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %1, i32 0)
  %4 = extractvalue %dx.types.CBufRet.i32 %3, 0
  %5 = add i32 %2, %4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 3, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 3, float* %11, align 4
  %12 = call i32 @dx.op.binary.i32(i32 40, i32 %5, i32 2)
  %13 = mul i32 %12, 2
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  %16 = mul i32 %12, 2
  %17 = add i32 %16, 1
  %18 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %17
  %19 = load float, float* %18, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %19)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!34}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !{!22}
!24 = i32 15
!25 = !{!15, !24}
!26 = !"SV_Position"
!27 = i8 9
!28 = i8 3
!29 = i8 4
!30 = !{!1, !26, !27, !28, !20, !29, !0, !29, !1, !21, !25}
!31 = !{!30}
!32 = !{!23, !31, null}
!33 = void ()* @vs
!34 = !{!33, !5, !32, !14, null}
; entry fs (fragment)
define void @fs() {
bb0:
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #0

attributes #0 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = i32 15
!10 = !{!8, !9}
!11 = !"SV_Target"
!12 = i8 9
!13 = i8 16
!14 = !{!1}
!15 = i8 0
!16 = i8 4
!17 = !{!1, !11, !12, !13, !14, !15, !0, !16, !1, !15, !10}
!18 = !{!17}
!19 = !{null, !18, null}
!20 = void ()* @fs
!21 = !"fs"
!22 = !{!20, !21, !19, null, null}
=== shader acid_blend ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %1, i32 0)
  %4 = extractvalue %dx.types.CBufRet.i32 %3, 0
  %5 = add i32 %2, %4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 3, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 3, float* %11, align 4
  %12 = call i32 @dx.op.binary.i32(i32 40, i32 %5, i32 2)
  %13 = mul i32 %12, 2
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  %16 = mul i32 %12, 2
  %17 = add i32 %16, 1
  %18 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %17
  %19 = load float, float* %18, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %19)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!34}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !{!22}
!24 = i32 15
!25 = !{!15, !24}
!26 = !"SV_Position"
!27 = i8 9
!28 = i8 3
!29 = i8 4
!30 = !{!1, !26, !27, !28, !20, !29, !0, !29, !1, !21, !25}
!31 = !{!30}
!32 = !{!23, !31, null}
!33 = void ()* @vs
!34 = !{!33, !5, !32, !14, null}
; entry fs_dst (fragment)
define void @fs_dst() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = fdiv float %1, 32
  %6 = fmul float 0.6, %5
  %7 = fsub float 0.8, %6
  %8 = fmul float 0.6, %5
  %9 = fadd float 0.2, %8
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %7)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float 0.4)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %9)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 0.8)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!26}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = i32 15
!10 = !{!8, !9}
!11 = !"SV_Position"
!12 = i8 9
!13 = i8 3
!14 = !{!1}
!15 = i8 4
!16 = i8 0
!17 = !{!1, !11, !12, !13, !14, !15, !0, !15, !1, !16, !10}
!18 = !{!17}
!19 = !"SV_Target"
!20 = i8 16
!21 = !{!1, !19, !12, !20, !14, !16, !0, !15, !1, !16, !10}
!22 = !{!21}
!23 = !{!18, !22, null}
!24 = void ()* @fs_dst
!25 = !"fs_dst"
!26 = !{!24, !25, !23, null, null}
; entry fs_src (fragment)
define void @fs_src() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = fdiv float %0, 32
  %6 = fsub float 1, %5
  %7 = fmul float 0.7, %5
  %8 = fadd float 0.2, %7
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0.6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %8)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!26}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = i32 15
!10 = !{!8, !9}
!11 = !"SV_Position"
!12 = i8 9
!13 = i8 3
!14 = !{!1}
!15 = i8 4
!16 = i8 0
!17 = !{!1, !11, !12, !13, !14, !15, !0, !15, !1, !16, !10}
!18 = !{!17}
!19 = !"SV_Target"
!20 = i8 16
!21 = !{!1, !19, !12, !20, !14, !16, !0, !15, !1, !16, !10}
!22 = !{!21}
!23 = !{!18, !22, null}
!24 = void ()* @fs_src
!25 = !"fs_src"
!26 = !{!24, !25, !23, null, null}
=== shader acid_sample ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %1, i32 0)
  %4 = extractvalue %dx.types.CBufRet.i32 %3, 0
  %5 = add i32 %2, %4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 3, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 3, float* %11, align 4
  %12 = call i32 @dx.op.binary.i32(i32 40, i32 %5, i32 2)
  %13 = mul i32 %12, 2
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  %16 = mul i32 %12, 2
  %17 = add i32 %16, 1
  %18 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %17
  %19 = load float, float* %18, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %19)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!34}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !{!22}
!24 = i32 15
!25 = !{!15, !24}
!26 = !"SV_Position"
!27 = i8 9
!28 = i8 3
!29 = i8 4
!30 = !{!1, !26, !27, !28, !20, !29, !0, !29, !1, !21, !25}
!31 = !{!30}
!32 = !{!23, !31, null}
!33 = void ()* @vs
!34 = !{!33, !5, !32, !14, null}
; entry fs (fragment)
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%struct.SamplerState = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }

define void @fs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 3, i32 0, i32 1, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 0, i1 false)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %6 = fdiv float 1, %5
  %7 = fdiv float %2, 32
  %8 = fdiv float %3, 32
  %9 = call %dx.types.ResRet.f32 @dx.op.sample.f32(i32 60, %dx.types.Handle %1, %dx.types.Handle %0, float %7, float %8, float undef, float undef, i32 0, i32 0, i32 undef, float undef)
  %10 = extractvalue %dx.types.ResRet.f32 %9, 0
  %11 = extractvalue %dx.types.ResRet.f32 %9, 1
  %12 = extractvalue %dx.types.ResRet.f32 %9, 2
  %13 = extractvalue %dx.types.ResRet.f32 %9, 3
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %10)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %11)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %12)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %13)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #1
declare %dx.types.ResRet.f32 @dx.op.sample.f32(i32, %dx.types.Handle, %dx.types.Handle, float, float, float, float, i32, i32, i32, float) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!20}
!dx.entryPoints = !{!39}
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
!22 = i32 15
!23 = !{!21, !22}
!24 = !"SV_Position"
!25 = i8 9
!26 = i8 3
!27 = !{!1}
!28 = i8 4
!29 = i8 0
!30 = !{!1, !24, !25, !26, !27, !28, !0, !28, !1, !29, !23}
!31 = !{!30}
!32 = !"SV_Target"
!33 = i8 16
!34 = !{!1, !32, !25, !33, !27, !29, !0, !28, !1, !29, !23}
!35 = !{!34}
!36 = !{!31, !35, null}
!37 = void ()* @fs
!38 = !"fs"
!39 = !{!37, !38, !36, !20, null}
=== shader acid_load ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %1, i32 0)
  %4 = extractvalue %dx.types.CBufRet.i32 %3, 0
  %5 = add i32 %2, %4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 3, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 3, float* %11, align 4
  %12 = call i32 @dx.op.binary.i32(i32 40, i32 %5, i32 2)
  %13 = mul i32 %12, 2
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  %16 = mul i32 %12, 2
  %17 = add i32 %16, 1
  %18 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %17
  %19 = load float, float* %18, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %19)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!34}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !{!22}
!24 = i32 15
!25 = !{!15, !24}
!26 = !"SV_Position"
!27 = i8 9
!28 = i8 3
!29 = i8 4
!30 = !{!1, !26, !27, !28, !20, !29, !0, !29, !1, !21, !25}
!31 = !{!30}
!32 = !{!23, !31, null}
!33 = void ()* @vs
!34 = !{!33, !5, !32, !14, null}
; entry fs (fragment)
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }

define void @fs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 0, i1 false)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %5 = fdiv float 1, %4
  %6 = fdiv float %1, 4
  %7 = fdiv float %2, 4
  %8 = fcmp oeq float %6, %6
  %9 = fcmp oeq float %7, %7
  %10 = select i1 %8, float %6, float 0
  %11 = select i1 %9, float %7, float 0
  %12 = call float @dx.op.binary.f32(i32 35, float %10, float -2147483600)
  %13 = call float @dx.op.binary.f32(i32 36, float %12, float 2147483500)
  %14 = call float @dx.op.binary.f32(i32 35, float %11, float -2147483600)
  %15 = call float @dx.op.binary.f32(i32 36, float %14, float 2147483500)
  %16 = fptosi float %13 to i32
  %17 = fptosi float %15 to i32
  %18 = fcmp oge float %10, 2147483600
  %19 = fcmp oge float %11, 2147483600
  %20 = select i1 %18, i32 2147483647, i32 %16
  %21 = select i1 %19, i32 2147483647, i32 %17
  %22 = call %dx.types.ResRet.f32 @dx.op.textureLoad.f32(i32 66, %dx.types.Handle %0, i32 0, i32 %20, i32 %21, i32 undef, i32 undef, i32 undef, i32 undef)
  %23 = extractvalue %dx.types.ResRet.f32 %22, 0
  %24 = extractvalue %dx.types.ResRet.f32 %22, 1
  %25 = extractvalue %dx.types.ResRet.f32 %22, 2
  %26 = extractvalue %dx.types.ResRet.f32 %22, 3
  %27 = fsub float 1, %23
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %23)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %27)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #1
declare float @dx.op.binary.f32(i32, float, float) #1
declare %dx.types.ResRet.f32 @dx.op.textureLoad.f32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!16}
!dx.entryPoints = !{!35}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %"class.Texture2D<vector<float, 4> >"* undef
!10 = !"t"
!11 = i32 9
!12 = !{!1, !11}
!13 = i32 2
!14 = !{!1, !9, !10, !1, !1, !0, !13, !1, !12}
!15 = !{!14}
!16 = !{!15, null, null, null}
!17 = i32 3
!18 = i32 15
!19 = !{!17, !18}
!20 = !"SV_Position"
!21 = i8 9
!22 = i8 3
!23 = !{!1}
!24 = i8 4
!25 = i8 0
!26 = !{!1, !20, !21, !22, !23, !24, !0, !24, !1, !25, !19}
!27 = !{!26}
!28 = !"SV_Target"
!29 = i8 16
!30 = !{!1, !28, !21, !29, !23, !25, !0, !24, !1, !25, !19}
!31 = !{!30}
!32 = !{!27, !31, null}
!33 = void ()* @fs
!34 = !"fs"
!35 = !{!33, !34, !32, !16, null}
=== shader acid_address ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %1, i32 0)
  %4 = extractvalue %dx.types.CBufRet.i32 %3, 0
  %5 = add i32 %2, %4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 3, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 3, float* %11, align 4
  %12 = call i32 @dx.op.binary.i32(i32 40, i32 %5, i32 2)
  %13 = mul i32 %12, 2
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  %16 = mul i32 %12, 2
  %17 = add i32 %16, 1
  %18 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %17
  %19 = load float, float* %18, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %19)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!34}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !{!22}
!24 = i32 15
!25 = !{!15, !24}
!26 = !"SV_Position"
!27 = i8 9
!28 = i8 3
!29 = i8 4
!30 = !{!1, !26, !27, !28, !20, !29, !0, !29, !1, !21, !25}
!31 = !{!30}
!32 = !{!23, !31, null}
!33 = void ()* @vs
!34 = !{!33, !5, !32, !14, null}
; entry fs (fragment)
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%struct.SamplerState = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }

define void @fs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 3, i32 0, i32 1, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 3, i32 1, i32 2, i1 false)
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 0, i1 false)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %6 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %7 = fdiv float 1, %6
  %8 = fdiv float %3, 32
  %9 = fdiv float %4, 32
  %10 = fmul float %8, 3
  %11 = fmul float %9, 3
  %12 = call %dx.types.ResRet.f32 @dx.op.sample.f32(i32 60, %dx.types.Handle %2, %dx.types.Handle %0, float %10, float %11, float undef, float undef, i32 0, i32 0, i32 undef, float undef)
  %13 = extractvalue %dx.types.ResRet.f32 %12, 0
  %14 = extractvalue %dx.types.ResRet.f32 %12, 1
  %15 = extractvalue %dx.types.ResRet.f32 %12, 2
  %16 = extractvalue %dx.types.ResRet.f32 %12, 3
  %17 = call %dx.types.ResRet.f32 @dx.op.sample.f32(i32 60, %dx.types.Handle %2, %dx.types.Handle %1, float %10, float %11, float undef, float undef, i32 0, i32 0, i32 undef, float undef)
  %18 = extractvalue %dx.types.ResRet.f32 %17, 0
  %19 = extractvalue %dx.types.ResRet.f32 %17, 1
  %20 = extractvalue %dx.types.ResRet.f32 %17, 2
  %21 = extractvalue %dx.types.ResRet.f32 %17, 3
  %22 = fcmp oge float %3, 16
  %23 = select i1 %22, float %18, float %13
  %24 = select i1 %22, float %19, float %14
  %25 = select i1 %22, float %20, float %15
  %26 = select i1 %22, float %21, float %16
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %23)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %24)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %25)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %26)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #1
declare %dx.types.ResRet.f32 @dx.op.sample.f32(i32, %dx.types.Handle, %dx.types.Handle, float, float, float, float, i32, i32, i32, float) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!22}
!dx.entryPoints = !{!41}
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
!10 = !"repeat_s"
!11 = !{!1, !9, !10, !1, !0, !0, !1, null}
!12 = !"mirror_s"
!13 = i32 2
!14 = !{!0, !9, !12, !1, !13, !0, !1, null}
!15 = %"class.Texture2D<vector<float, 4> >"* undef
!16 = !"t"
!17 = i32 9
!18 = !{!1, !17}
!19 = !{!1, !15, !16, !1, !1, !0, !13, !1, !18}
!20 = !{!19}
!21 = !{!11, !14}
!22 = !{!20, null, null, !21}
!23 = i32 3
!24 = i32 15
!25 = !{!23, !24}
!26 = !"SV_Position"
!27 = i8 9
!28 = i8 3
!29 = !{!1}
!30 = i8 4
!31 = i8 0
!32 = !{!1, !26, !27, !28, !29, !30, !0, !30, !1, !31, !25}
!33 = !{!32}
!34 = !"SV_Target"
!35 = i8 16
!36 = !{!1, !34, !27, !35, !29, !31, !0, !30, !1, !31, !25}
!37 = !{!36}
!38 = !{!33, !37, null}
!39 = void ()* @fs
!40 = !"fs"
!41 = !{!39, !40, !38, !22, null}
=== shader acid_mip ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %1, i32 0)
  %4 = extractvalue %dx.types.CBufRet.i32 %3, 0
  %5 = add i32 %2, %4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 3, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 3, float* %11, align 4
  %12 = call i32 @dx.op.binary.i32(i32 40, i32 %5, i32 2)
  %13 = mul i32 %12, 2
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  %16 = mul i32 %12, 2
  %17 = add i32 %16, 1
  %18 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %17
  %19 = load float, float* %18, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %19)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!34}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !{!22}
!24 = i32 15
!25 = !{!15, !24}
!26 = !"SV_Position"
!27 = i8 9
!28 = i8 3
!29 = i8 4
!30 = !{!1, !26, !27, !28, !20, !29, !0, !29, !1, !21, !25}
!31 = !{!30}
!32 = !{!23, !31, null}
!33 = void ()* @vs
!34 = !{!33, !5, !32, !14, null}
; entry fs (fragment)
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%struct.SamplerState = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }

define void @fs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 3, i32 0, i32 1, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 0, i1 false)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %6 = fdiv float 1, %5
  %7 = fdiv float %2, 8
  %8 = fdiv float %3, 8
  %9 = call float @dx.op.unary.f32(i32 22, float %7)
  %10 = call float @dx.op.unary.f32(i32 22, float %8)
  %11 = fdiv float %2, 8
  %12 = call float @dx.op.unary.f32(i32 27, float %11)
  %13 = call %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32 62, %dx.types.Handle %1, %dx.types.Handle %0, float %9, float %10, float undef, float undef, i32 0, i32 0, i32 undef, float %12)
  %14 = extractvalue %dx.types.ResRet.f32 %13, 0
  %15 = extractvalue %dx.types.ResRet.f32 %13, 1
  %16 = extractvalue %dx.types.ResRet.f32 %13, 2
  %17 = extractvalue %dx.types.ResRet.f32 %13, 3
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %14)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %16)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %17)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #1
declare float @dx.op.unary.f32(i32, float) #1
declare %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32, %dx.types.Handle, %dx.types.Handle, float, float, float, float, i32, i32, i32, float) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!20}
!dx.entryPoints = !{!39}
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
!22 = i32 15
!23 = !{!21, !22}
!24 = !"SV_Position"
!25 = i8 9
!26 = i8 3
!27 = !{!1}
!28 = i8 4
!29 = i8 0
!30 = !{!1, !24, !25, !26, !27, !28, !0, !28, !1, !29, !23}
!31 = !{!30}
!32 = !"SV_Target"
!33 = i8 16
!34 = !{!1, !32, !25, !33, !27, !29, !0, !28, !1, !29, !23}
!35 = !{!34}
!36 = !{!31, !35, null}
!37 = void ()* @fs
!38 = !"fs"
!39 = !{!37, !38, !36, !20, null}
=== shader tri ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %1, i32 0)
  %4 = extractvalue %dx.types.CBufRet.i32 %3, 0
  %5 = add i32 %2, %4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 1, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 1, float* %11, align 4
  %12 = call i32 @dx.op.binary.i32(i32 40, i32 %5, i32 2)
  %13 = mul i32 %12, 2
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  %16 = mul i32 %12, 2
  %17 = add i32 %16, 1
  %18 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %17
  %19 = load float, float* %18, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %19)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!34}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !{!22}
!24 = i32 15
!25 = !{!15, !24}
!26 = !"SV_Position"
!27 = i8 9
!28 = i8 3
!29 = i8 4
!30 = !{!1, !26, !27, !28, !20, !29, !0, !29, !1, !21, !25}
!31 = !{!30}
!32 = !{!23, !31, null}
!33 = void ()* @vs
!34 = !{!33, !5, !32, !14, null}
; entry fs (fragment)
define void @fs() {
bb0:
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #0

attributes #0 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = i32 15
!10 = !{!8, !9}
!11 = !"SV_Target"
!12 = i8 9
!13 = i8 16
!14 = !{!1}
!15 = i8 0
!16 = i8 4
!17 = !{!1, !11, !12, !13, !14, !15, !0, !16, !1, !15, !10}
!18 = !{!17}
!19 = !{null, !18, null}
!20 = void ()* @fs
!21 = !"fs"
!22 = !{!20, !21, !19, null, null}
=== shader uniform_color ===
; entry vs (vertex)
define void @vs() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %1)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!26}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !8}
!10 = !"LOC"
!11 = i8 9
!12 = i8 0
!13 = !{!1}
!14 = i8 2
!15 = !{!1, !10, !11, !12, !13, !12, !0, !14, !1, !12, !9}
!16 = !{!15}
!17 = i32 15
!18 = !{!8, !17}
!19 = !"SV_Position"
!20 = i8 3
!21 = i8 4
!22 = !{!1, !19, !11, !20, !13, !21, !0, !21, !1, !12, !18}
!23 = !{!22}
!24 = !{!16, !23, null}
!25 = void ()* @vs
!26 = !{!25, !5, !24, null, null}
; entry fs (fragment)
%cbuffer.u = type { [1 x <4 x i32>] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.f32 = type { float, float, float, float }

define void @fs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)
  %2 = extractvalue %dx.types.CBufRet.f32 %1, 0
  %3 = extractvalue %dx.types.CBufRet.f32 %1, 1
  %4 = extractvalue %dx.types.CBufRet.f32 %1, 2
  %5 = extractvalue %dx.types.CBufRet.f32 %1, 3
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %2)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %3)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %4)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %5)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32, %dx.types.Handle, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!29}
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
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = i32 15
!17 = !{!15, !16}
!18 = !"SV_Target"
!19 = i8 9
!20 = i8 16
!21 = !{!1}
!22 = i8 0
!23 = i8 4
!24 = !{!1, !18, !19, !20, !21, !22, !0, !23, !1, !22, !17}
!25 = !{!24}
!26 = !{null, !25, null}
!27 = void ()* @fs
!28 = !"fs"
!29 = !{!27, !28, !26, !14, null}
=== shader compute_round_trip ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.i32 = type { i32, i32, i32, i32, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.threadId.i32(i32 93, i32 0)
  %2 = call i32 @dx.op.threadId.i32(i32 93, i32 1)
  %3 = call i32 @dx.op.threadId.i32(i32 93, i32 2)
  %4 = mul i32 %1, 4
  %5 = call %dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32 68, %dx.types.Handle %0, i32 %4, i32 undef)
  %6 = extractvalue %dx.types.ResRet.i32 %5, 0
  %7 = mul i32 %6, 2
  %8 = add i32 %7, 1
  %9 = mul i32 %1, 4
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 %9, i32 undef, i32 %8, i32 undef, i32 undef, i32 undef, i8 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.threadId.i32(i32, i32) #1
declare %dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32, %dx.types.Handle, i32, i32) #0
declare void @dx.op.bufferStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i8) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %struct.RWByteAddressBuffer* undef
!10 = !"data"
!11 = i32 11
!12 = !{!1, !9, !10, !1, !1, !0, !11, !8, !8, !8, null}
!13 = !{!12}
!14 = !{null, !13, null, null}
!15 = i64 16
!16 = i32 4
!17 = i32 8
!18 = !{!17, !0, !0}
!19 = !{!1, !15, !16, !18}
!20 = void ()* @main
!21 = !"main"
!22 = !{!20, !21, null, !14, !19}
=== shader storage_r32float ===
; entry main (compute)
%"class.RWTexture2D<float>" = type { float }
%dx.types.Handle = type { i8* }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.threadId.i32(i32 93, i32 0)
  %2 = call i32 @dx.op.threadId.i32(i32 93, i32 1)
  %3 = call i32 @dx.op.threadId.i32(i32 93, i32 2)
  %4 = uitofp i32 %1 to float
  %5 = uitofp i32 %2 to float
  %6 = fmul float %5, 100
  %7 = fadd float %4, %6
  call void @dx.op.textureStore.f32(i32 67, %dx.types.Handle %0, i32 %1, i32 %2, i32 undef, float %7, float 0, float 0, float 0, i8 15)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.threadId.i32(i32, i32) #1
declare void @dx.op.textureStore.f32(i32, %dx.types.Handle, i32, i32, i32, float, float, float, float, i8) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!16}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %"class.RWTexture2D<float>"* undef
!10 = !"out"
!11 = i32 9
!12 = !{!1, !11}
!13 = i32 2
!14 = !{!1, !9, !10, !1, !1, !0, !13, !8, !8, !8, !12}
!15 = !{!14}
!16 = !{null, !15, null, null}
!17 = i32 4
!18 = !{!17, !17, !0}
!19 = !{!17, !18}
!20 = void ()* @main
!21 = !"main"
!22 = !{!20, !21, null, !16, !19}
=== shader storage_r8unorm ===
; entry main (compute)
%"class.RWTexture2D<float>" = type { float }
%dx.types.Handle = type { i8* }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.threadId.i32(i32 93, i32 0)
  %2 = call i32 @dx.op.threadId.i32(i32 93, i32 1)
  %3 = call i32 @dx.op.threadId.i32(i32 93, i32 2)
  %4 = uitofp i32 %1 to float
  %5 = fdiv float %4, 255
  call void @dx.op.textureStore.f32(i32 67, %dx.types.Handle %0, i32 %1, i32 %2, i32 undef, float %5, float 0, float 0, float 0, i8 15)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.threadId.i32(i32, i32) #1
declare void @dx.op.textureStore.f32(i32, %dx.types.Handle, i32, i32, i32, float, float, float, float, i8) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!16}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %"class.RWTexture2D<float>"* undef
!10 = !"out"
!11 = i32 9
!12 = !{!1, !11}
!13 = i32 2
!14 = !{!1, !9, !10, !1, !1, !0, !13, !8, !8, !8, !12}
!15 = !{!14}
!16 = !{null, !15, null, null}
!17 = i32 4
!18 = !{!17, !17, !0}
!19 = !{!17, !18}
!20 = void ()* @main
!21 = !"main"
!22 = !{!20, !21, null, !16, !19}
=== shader msaa ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = alloca [6 x float], align 4
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %3 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %4 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %2, i32 0)
  %5 = extractvalue %dx.types.CBufRet.i32 %4, 0
  %6 = add i32 %3, %5
  %7 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %8 = extractvalue %dx.types.CBufRet.i32 %4, 1
  %9 = add i32 %7, %8
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %11, align 4
  %12 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 1, float* %12, align 4
  %13 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %13, align 4
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %14, align 4
  %15 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 1, float* %15, align 4
  %16 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 0
  store float -1, float* %16, align 4
  %17 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 1
  store float -1, float* %17, align 4
  %18 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 2
  store float 3, float* %18, align 4
  %19 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 3
  store float -1, float* %19, align 4
  %20 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 4
  store float -1, float* %20, align 4
  %21 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 5
  store float 3, float* %21, align 4
  %22 = icmp eq i32 %9, 0
  br i1 %22, label bb1, label bb2
bb1:
  %23 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %24 = mul i32 %23, 2
  %25 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %24
  %26 = load float, float* %25, align 4
  %27 = mul i32 %23, 2
  %28 = add i32 %27, 1
  %29 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %28
  %30 = load float, float* %29, align 4
  br label bb3
bb2:
  %31 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %32 = mul i32 %31, 2
  %33 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %32
  %34 = load float, float* %33, align 4
  %35 = mul i32 %31, 2
  %36 = add i32 %35, 1
  %37 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %36
  %38 = load float, float* %37, align 4
  br label bb3
bb3:
  %39 = phi float [ %26, bb1 ], [ %34, bb2 ]
  %40 = phi float [ %30, bb1 ], [ %38, bb2 ]
  %41 = phi float [ 0.3, bb1 ], [ 0.7, bb2 ]
  %42 = phi float [ 1, bb1 ], [ 0, bb2 ]
  %43 = phi float [ 0, bb1 ], [ 1, bb2 ]
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %39)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %40)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %41)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %42)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %43)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!39}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !"SV_InstanceID"
!24 = i8 2
!25 = !{!0, !23, !18, !24, !20, !21, !0, !19, !0, !21, !16}
!26 = !{!22, !25}
!27 = i32 15
!28 = !{!15, !27}
!29 = !"SV_Position"
!30 = i8 9
!31 = i8 3
!32 = i8 4
!33 = !{!1, !29, !30, !31, !20, !32, !0, !32, !1, !21, !28}
!34 = !"LOC"
!35 = !{!0, !34, !30, !21, !20, !24, !0, !32, !0, !21, !28}
!36 = !{!33, !35}
!37 = !{!26, !36, null}
!38 = void ()* @vs
!39 = !{!38, !5, !37, !14, null}
; entry fs (fragment)
define void @fs() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %6 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %7 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 2, i32 undef)
  %8 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 3, i32 undef)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %7)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %8)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!29}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = i32 15
!10 = !{!8, !9}
!11 = !"SV_Position"
!12 = i8 9
!13 = i8 3
!14 = !{!1}
!15 = i8 4
!16 = i8 0
!17 = !{!1, !11, !12, !13, !14, !15, !0, !15, !1, !16, !10}
!18 = !"LOC"
!19 = i8 2
!20 = !{!0, !18, !12, !16, !14, !19, !0, !15, !0, !16, !10}
!21 = !{!17, !20}
!22 = !"SV_Target"
!23 = i8 16
!24 = !{!1, !22, !12, !23, !14, !16, !0, !15, !1, !16, !10}
!25 = !{!24}
!26 = !{!21, !25, null}
!27 = void ()* @fs
!28 = !"fs"
!29 = !{!27, !28, !26, null, null}
=== shader reversed_z ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = alloca [6 x float], align 4
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %3 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %4 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %2, i32 0)
  %5 = extractvalue %dx.types.CBufRet.i32 %4, 0
  %6 = add i32 %3, %5
  %7 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %8 = extractvalue %dx.types.CBufRet.i32 %4, 1
  %9 = add i32 %7, %8
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %11, align 4
  %12 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 1, float* %12, align 4
  %13 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %13, align 4
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %14, align 4
  %15 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 1, float* %15, align 4
  %16 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 0
  store float -1, float* %16, align 4
  %17 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 1
  store float -1, float* %17, align 4
  %18 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 2
  store float 3, float* %18, align 4
  %19 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 3
  store float -1, float* %19, align 4
  %20 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 4
  store float -1, float* %20, align 4
  %21 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 5
  store float 3, float* %21, align 4
  %22 = icmp eq i32 %9, 0
  br i1 %22, label bb1, label bb2
bb1:
  %23 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %24 = mul i32 %23, 2
  %25 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %24
  %26 = load float, float* %25, align 4
  %27 = mul i32 %23, 2
  %28 = add i32 %27, 1
  %29 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %28
  %30 = load float, float* %29, align 4
  br label bb3
bb2:
  %31 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %32 = mul i32 %31, 2
  %33 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %32
  %34 = load float, float* %33, align 4
  %35 = mul i32 %31, 2
  %36 = add i32 %35, 1
  %37 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %36
  %38 = load float, float* %37, align 4
  br label bb3
bb3:
  %39 = phi float [ %26, bb1 ], [ %34, bb2 ]
  %40 = phi float [ %30, bb1 ], [ %38, bb2 ]
  %41 = phi float [ 0.7, bb1 ], [ 0.3, bb2 ]
  %42 = phi float [ 1, bb1 ], [ 0, bb2 ]
  %43 = phi float [ 0, bb1 ], [ 1, bb2 ]
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %39)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %40)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %41)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %42)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %43)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!39}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !"SV_InstanceID"
!24 = i8 2
!25 = !{!0, !23, !18, !24, !20, !21, !0, !19, !0, !21, !16}
!26 = !{!22, !25}
!27 = i32 15
!28 = !{!15, !27}
!29 = !"SV_Position"
!30 = i8 9
!31 = i8 3
!32 = i8 4
!33 = !{!1, !29, !30, !31, !20, !32, !0, !32, !1, !21, !28}
!34 = !"LOC"
!35 = !{!0, !34, !30, !21, !20, !24, !0, !32, !0, !21, !28}
!36 = !{!33, !35}
!37 = !{!26, !36, null}
!38 = void ()* @vs
!39 = !{!38, !5, !37, !14, null}
; entry fs (fragment)
define void @fs() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %6 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %7 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 2, i32 undef)
  %8 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 3, i32 undef)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %7)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %8)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!29}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = i32 15
!10 = !{!8, !9}
!11 = !"SV_Position"
!12 = i8 9
!13 = i8 3
!14 = !{!1}
!15 = i8 4
!16 = i8 0
!17 = !{!1, !11, !12, !13, !14, !15, !0, !15, !1, !16, !10}
!18 = !"LOC"
!19 = i8 2
!20 = !{!0, !18, !12, !16, !14, !19, !0, !15, !0, !16, !10}
!21 = !{!17, !20}
!22 = !"SV_Target"
!23 = i8 16
!24 = !{!1, !22, !12, !23, !14, !16, !0, !15, !1, !16, !10}
!25 = !{!24}
!26 = !{!21, !25, null}
!27 = void ()* @fs
!28 = !"fs"
!29 = !{!27, !28, !26, null, null}
=== shader stencil ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = alloca [6 x float], align 4
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %3 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %4 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %2, i32 0)
  %5 = extractvalue %dx.types.CBufRet.i32 %4, 0
  %6 = add i32 %3, %5
  %7 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %8 = extractvalue %dx.types.CBufRet.i32 %4, 1
  %9 = add i32 %7, %8
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %11, align 4
  %12 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 1, float* %12, align 4
  %13 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %13, align 4
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %14, align 4
  %15 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 1, float* %15, align 4
  %16 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 0
  store float -1, float* %16, align 4
  %17 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 1
  store float -1, float* %17, align 4
  %18 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 2
  store float 3, float* %18, align 4
  %19 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 3
  store float -1, float* %19, align 4
  %20 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 4
  store float -1, float* %20, align 4
  %21 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 5
  store float 3, float* %21, align 4
  %22 = icmp eq i32 %9, 0
  br i1 %22, label bb1, label bb2
bb1:
  %23 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %24 = mul i32 %23, 2
  %25 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %24
  %26 = load float, float* %25, align 4
  %27 = mul i32 %23, 2
  %28 = add i32 %27, 1
  %29 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %28
  %30 = load float, float* %29, align 4
  br label bb3
bb2:
  %31 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %32 = mul i32 %31, 2
  %33 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %32
  %34 = load float, float* %33, align 4
  %35 = mul i32 %31, 2
  %36 = add i32 %35, 1
  %37 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %36
  %38 = load float, float* %37, align 4
  br label bb3
bb3:
  %39 = phi float [ %26, bb1 ], [ %34, bb2 ]
  %40 = phi float [ %30, bb1 ], [ %38, bb2 ]
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %39)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %40)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0.5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!37}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !"SV_InstanceID"
!24 = i8 2
!25 = !{!0, !23, !18, !24, !20, !21, !0, !19, !0, !21, !16}
!26 = !{!22, !25}
!27 = i32 15
!28 = !{!15, !27}
!29 = !"SV_Position"
!30 = i8 9
!31 = i8 3
!32 = i8 4
!33 = !{!1, !29, !30, !31, !20, !32, !0, !32, !1, !21, !28}
!34 = !{!33}
!35 = !{!26, !34, null}
!36 = void ()* @vs
!37 = !{!36, !5, !35, !14, null}
; entry fs (fragment)
define void @fs() {
bb0:
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #0

attributes #0 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = i32 15
!10 = !{!8, !9}
!11 = !"SV_Target"
!12 = i8 9
!13 = i8 16
!14 = !{!1}
!15 = i8 0
!16 = i8 4
!17 = !{!1, !11, !12, !13, !14, !15, !0, !16, !1, !15, !10}
!18 = !{!17}
!19 = !{null, !18, null}
!20 = void ()* @fs
!21 = !"fs"
!22 = !{!20, !21, !19, null, null}
=== shader tiny ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %2 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %0, i32 0)
  %3 = extractvalue %dx.types.CBufRet.i32 %2, 0
  %4 = add i32 %1, %3
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!34}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = !{!1, !9, !10, !11, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 3
!16 = !{!15, !0}
!17 = !"SV_VertexID"
!18 = i8 5
!19 = i8 1
!20 = !{!1}
!21 = i8 0
!22 = !{!1, !17, !18, !19, !20, !21, !0, !19, !1, !21, !16}
!23 = !{!22}
!24 = i32 15
!25 = !{!15, !24}
!26 = !"SV_Position"
!27 = i8 9
!28 = i8 3
!29 = i8 4
!30 = !{!1, !26, !27, !28, !20, !29, !0, !29, !1, !21, !25}
!31 = !{!30}
!32 = !{!23, !31, null}
!33 = void ()* @vs
!34 = !{!33, !5, !32, !14, null}
; entry fs (fragment)
define void @fs() {
bb0:
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #0

attributes #0 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = i32 15
!10 = !{!8, !9}
!11 = !"SV_Target"
!12 = i8 9
!13 = i8 16
!14 = !{!1}
!15 = i8 0
!16 = i8 4
!17 = !{!1, !11, !12, !13, !14, !15, !0, !16, !1, !15, !10}
!18 = !{!17}
!19 = !{null, !18, null}
!20 = void ()* @fs
!21 = !"fs"
!22 = !{!20, !21, !19, null, null}
; entry cs (compute)
define void @cs() {
bb0:
  ret void
}


!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!12}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 4
!9 = !{!0, !0, !0}
!10 = !{!8, !9}
!11 = void ()* @cs
!12 = !{!11, !5, null, null, !10}
