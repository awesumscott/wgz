=== shader acid_compute ===
; not emitted: it reaches a resource, a texture, arrayLength or num_workgroups (DXIL X3)
=== shader acid_r8_storage ===
; not emitted: it reaches a resource, a texture, arrayLength or num_workgroups (DXIL X3)
=== shader timing_busy ===
; not emitted: it reaches a resource, a texture, arrayLength or num_workgroups (DXIL X3)
=== shader acid_depth_near ===
; entry vs (vertex)
define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %2 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %2, align 4
  %3 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %3, align 4
  %4 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 3, float* %4, align 4
  %5 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %5, align 4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 3, float* %7, align 4
  %8 = call i32 @dx.op.binary.i32(i32 40, i32 %1, i32 2)
  %9 = mul i32 %8, 2
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %9
  %11 = load float, float* %10, align 4
  %12 = mul i32 %8, 2
  %13 = add i32 %12, 1
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %11)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!27}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = !"SV_VertexID"
!11 = i8 5
!12 = i8 1
!13 = !{!1}
!14 = i8 0
!15 = !{!1, !10, !11, !12, !13, !14, !0, !12, !1, !14, !9}
!16 = !{!15}
!17 = i32 15
!18 = !{!8, !17}
!19 = !"SV_Position"
!20 = i8 9
!21 = i8 3
!22 = i8 4
!23 = !{!1, !19, !20, !21, !13, !22, !0, !22, !1, !14, !18}
!24 = !{!23}
!25 = !{!16, !24, null}
!26 = void ()* @vs
!27 = !{!26, !5, !25, null, null}
; entry vs2 (vertex)
define void @vs2() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = alloca [6 x float], align 4
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %4 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float 0.9, float* %4, align 4
  %5 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %5, align 4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float 0.9, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float -1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 0
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 1
  store float -1, float* %11, align 4
  %12 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 2
  store float 3, float* %12, align 4
  %13 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 3
  store float -1, float* %13, align 4
  %14 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 4
  store float -1, float* %14, align 4
  %15 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 5
  store float 3, float* %15, align 4
  %16 = icmp eq i32 %3, 0
  br i1 %16, label bb1, label bb2
bb1:
  %17 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 2)
  %18 = mul i32 %17, 2
  %19 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %18
  %20 = load float, float* %19, align 4
  %21 = mul i32 %17, 2
  %22 = add i32 %21, 1
  %23 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %22
  %24 = load float, float* %23, align 4
  br label bb3
bb2:
  %25 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 2)
  %26 = mul i32 %25, 2
  %27 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %26
  %28 = load float, float* %27, align 4
  %29 = mul i32 %25, 2
  %30 = add i32 %29, 1
  %31 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %30
  %32 = load float, float* %31, align 4
  br label bb3
bb3:
  %33 = phi float [ %20, bb1 ], [ %28, bb2 ]
  %34 = phi float [ %24, bb1 ], [ %32, bb2 ]
  %35 = phi float [ 0.3, bb1 ], [ 0.7, bb2 ]
  %36 = phi float [ 1, bb1 ], [ 0, bb2 ]
  %37 = phi float [ 0, bb1 ], [ 1, bb2 ]
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %33)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %34)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %35)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %36)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %37)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 3, float 1)
  ret void
}

declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!33}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = !"SV_VertexID"
!11 = i8 5
!12 = i8 1
!13 = !{!1}
!14 = i8 0
!15 = !{!1, !10, !11, !12, !13, !14, !0, !12, !1, !14, !9}
!16 = !"SV_InstanceID"
!17 = i8 2
!18 = !{!0, !16, !11, !17, !13, !14, !0, !12, !0, !14, !9}
!19 = !{!15, !18}
!20 = i32 15
!21 = !{!8, !20}
!22 = !"SV_Position"
!23 = i8 9
!24 = i8 3
!25 = i8 4
!26 = !{!1, !22, !23, !24, !13, !25, !0, !25, !1, !14, !21}
!27 = !"LOC"
!28 = !{!0, !27, !23, !14, !13, !17, !0, !25, !0, !14, !21}
!29 = !{!26, !28}
!30 = !{!19, !29, null}
!31 = void ()* @vs2
!32 = !"vs2"
!33 = !{!31, !32, !30, null, null}
; entry fs2 (fragment)
define void @fs2() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %6 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 2, i32 undef)
  %7 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 3, i32 undef)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %4)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %7)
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
define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %2 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %2, align 4
  %3 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %3, align 4
  %4 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 3, float* %4, align 4
  %5 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %5, align 4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 3, float* %7, align 4
  %8 = call i32 @dx.op.binary.i32(i32 40, i32 %1, i32 2)
  %9 = mul i32 %8, 2
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %9
  %11 = load float, float* %10, align 4
  %12 = mul i32 %8, 2
  %13 = add i32 %12, 1
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %11)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!27}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = !"SV_VertexID"
!11 = i8 5
!12 = i8 1
!13 = !{!1}
!14 = i8 0
!15 = !{!1, !10, !11, !12, !13, !14, !0, !12, !1, !14, !9}
!16 = !{!15}
!17 = i32 15
!18 = !{!8, !17}
!19 = !"SV_Position"
!20 = i8 9
!21 = i8 3
!22 = i8 4
!23 = !{!1, !19, !20, !21, !13, !22, !0, !22, !1, !14, !18}
!24 = !{!23}
!25 = !{!16, !24, null}
!26 = void ()* @vs
!27 = !{!26, !5, !25, null, null}
; entry vs2 (vertex)
define void @vs2() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = alloca [6 x float], align 4
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %4 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float 0.9, float* %4, align 4
  %5 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %5, align 4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float 0.9, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float -1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 0
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 1
  store float -1, float* %11, align 4
  %12 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 2
  store float 3, float* %12, align 4
  %13 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 3
  store float -1, float* %13, align 4
  %14 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 4
  store float -1, float* %14, align 4
  %15 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 5
  store float 3, float* %15, align 4
  %16 = icmp eq i32 %3, 0
  br i1 %16, label bb1, label bb2
bb1:
  %17 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 2)
  %18 = mul i32 %17, 2
  %19 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %18
  %20 = load float, float* %19, align 4
  %21 = mul i32 %17, 2
  %22 = add i32 %21, 1
  %23 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %22
  %24 = load float, float* %23, align 4
  br label bb3
bb2:
  %25 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 2)
  %26 = mul i32 %25, 2
  %27 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %26
  %28 = load float, float* %27, align 4
  %29 = mul i32 %25, 2
  %30 = add i32 %29, 1
  %31 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %30
  %32 = load float, float* %31, align 4
  br label bb3
bb3:
  %33 = phi float [ %20, bb1 ], [ %28, bb2 ]
  %34 = phi float [ %24, bb1 ], [ %32, bb2 ]
  %35 = phi float [ 0.7, bb1 ], [ 0.3, bb2 ]
  %36 = phi float [ 1, bb1 ], [ 0, bb2 ]
  %37 = phi float [ 0, bb1 ], [ 1, bb2 ]
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %33)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %34)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %35)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %36)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %37)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 3, float 1)
  ret void
}

declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!33}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = !"SV_VertexID"
!11 = i8 5
!12 = i8 1
!13 = !{!1}
!14 = i8 0
!15 = !{!1, !10, !11, !12, !13, !14, !0, !12, !1, !14, !9}
!16 = !"SV_InstanceID"
!17 = i8 2
!18 = !{!0, !16, !11, !17, !13, !14, !0, !12, !0, !14, !9}
!19 = !{!15, !18}
!20 = i32 15
!21 = !{!8, !20}
!22 = !"SV_Position"
!23 = i8 9
!24 = i8 3
!25 = i8 4
!26 = !{!1, !22, !23, !24, !13, !25, !0, !25, !1, !14, !21}
!27 = !"LOC"
!28 = !{!0, !27, !23, !14, !13, !17, !0, !25, !0, !14, !21}
!29 = !{!26, !28}
!30 = !{!19, !29, null}
!31 = void ()* @vs2
!32 = !"vs2"
!33 = !{!31, !32, !30, null, null}
; entry fs2 (fragment)
define void @fs2() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %6 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 2, i32 undef)
  %7 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 3, i32 undef)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %4)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %7)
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
define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %2 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %2, align 4
  %3 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %3, align 4
  %4 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 3, float* %4, align 4
  %5 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %5, align 4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 3, float* %7, align 4
  %8 = call i32 @dx.op.binary.i32(i32 40, i32 %1, i32 2)
  %9 = mul i32 %8, 2
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %9
  %11 = load float, float* %10, align 4
  %12 = mul i32 %8, 2
  %13 = add i32 %12, 1
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %11)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!27}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = !"SV_VertexID"
!11 = i8 5
!12 = i8 1
!13 = !{!1}
!14 = i8 0
!15 = !{!1, !10, !11, !12, !13, !14, !0, !12, !1, !14, !9}
!16 = !{!15}
!17 = i32 15
!18 = !{!8, !17}
!19 = !"SV_Position"
!20 = i8 9
!21 = i8 3
!22 = i8 4
!23 = !{!1, !19, !20, !21, !13, !22, !0, !22, !1, !14, !18}
!24 = !{!23}
!25 = !{!16, !24, null}
!26 = void ()* @vs
!27 = !{!26, !5, !25, null, null}
; entry vs2 (vertex)
define void @vs2() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = alloca [6 x float], align 4
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %4 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float 0.9, float* %4, align 4
  %5 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %5, align 4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float 0.9, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float -1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 0
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 1
  store float -1, float* %11, align 4
  %12 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 2
  store float 3, float* %12, align 4
  %13 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 3
  store float -1, float* %13, align 4
  %14 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 4
  store float -1, float* %14, align 4
  %15 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 5
  store float 3, float* %15, align 4
  %16 = icmp eq i32 %3, 0
  br i1 %16, label bb1, label bb2
bb1:
  %17 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 2)
  %18 = mul i32 %17, 2
  %19 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %18
  %20 = load float, float* %19, align 4
  %21 = mul i32 %17, 2
  %22 = add i32 %21, 1
  %23 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %22
  %24 = load float, float* %23, align 4
  br label bb3
bb2:
  %25 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 2)
  %26 = mul i32 %25, 2
  %27 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %26
  %28 = load float, float* %27, align 4
  %29 = mul i32 %25, 2
  %30 = add i32 %29, 1
  %31 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %30
  %32 = load float, float* %31, align 4
  br label bb3
bb3:
  %33 = phi float [ %20, bb1 ], [ %28, bb2 ]
  %34 = phi float [ %24, bb1 ], [ %32, bb2 ]
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %33)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %34)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0.5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!31}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = !"SV_VertexID"
!11 = i8 5
!12 = i8 1
!13 = !{!1}
!14 = i8 0
!15 = !{!1, !10, !11, !12, !13, !14, !0, !12, !1, !14, !9}
!16 = !"SV_InstanceID"
!17 = i8 2
!18 = !{!0, !16, !11, !17, !13, !14, !0, !12, !0, !14, !9}
!19 = !{!15, !18}
!20 = i32 15
!21 = !{!8, !20}
!22 = !"SV_Position"
!23 = i8 9
!24 = i8 3
!25 = i8 4
!26 = !{!1, !22, !23, !24, !13, !25, !0, !25, !1, !14, !21}
!27 = !{!26}
!28 = !{!19, !27, null}
!29 = void ()* @vs2
!30 = !"vs2"
!31 = !{!29, !30, !28, null, null}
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
define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %2 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %2, align 4
  %3 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %3, align 4
  %4 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 3, float* %4, align 4
  %5 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %5, align 4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 3, float* %7, align 4
  %8 = call i32 @dx.op.binary.i32(i32 40, i32 %1, i32 2)
  %9 = mul i32 %8, 2
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %9
  %11 = load float, float* %10, align 4
  %12 = mul i32 %8, 2
  %13 = add i32 %12, 1
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %11)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!27}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = !"SV_VertexID"
!11 = i8 5
!12 = i8 1
!13 = !{!1}
!14 = i8 0
!15 = !{!1, !10, !11, !12, !13, !14, !0, !12, !1, !14, !9}
!16 = !{!15}
!17 = i32 15
!18 = !{!8, !17}
!19 = !"SV_Position"
!20 = i8 9
!21 = i8 3
!22 = i8 4
!23 = !{!1, !19, !20, !21, !13, !22, !0, !22, !1, !14, !18}
!24 = !{!23}
!25 = !{!16, !24, null}
!26 = void ()* @vs
!27 = !{!26, !5, !25, null, null}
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
define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %2 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %2, align 4
  %3 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %3, align 4
  %4 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 3, float* %4, align 4
  %5 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %5, align 4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 3, float* %7, align 4
  %8 = call i32 @dx.op.binary.i32(i32 40, i32 %1, i32 2)
  %9 = mul i32 %8, 2
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %9
  %11 = load float, float* %10, align 4
  %12 = mul i32 %8, 2
  %13 = add i32 %12, 1
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %11)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!27}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = !"SV_VertexID"
!11 = i8 5
!12 = i8 1
!13 = !{!1}
!14 = i8 0
!15 = !{!1, !10, !11, !12, !13, !14, !0, !12, !1, !14, !9}
!16 = !{!15}
!17 = i32 15
!18 = !{!8, !17}
!19 = !"SV_Position"
!20 = i8 9
!21 = i8 3
!22 = i8 4
!23 = !{!1, !19, !20, !21, !13, !22, !0, !22, !1, !14, !18}
!24 = !{!23}
!25 = !{!16, !24, null}
!26 = void ()* @vs
!27 = !{!26, !5, !25, null, null}
; entry fs_dst (fragment)
define void @fs_dst() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float %1, 32
  %5 = fmul float 0.6, %4
  %6 = fsub float 0.8, %5
  %7 = fmul float 0.6, %4
  %8 = fadd float 0.2, %7
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float 0.4)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %8)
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
  %4 = fdiv float %0, 32
  %5 = fsub float 1, %4
  %6 = fmul float 0.7, %4
  %7 = fadd float 0.2, %6
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %4)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0.6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %7)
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
; not emitted: it reaches a resource, a texture, arrayLength or num_workgroups (DXIL X3)
=== shader acid_load ===
; not emitted: it reaches a resource, a texture, arrayLength or num_workgroups (DXIL X3)
=== shader acid_address ===
; not emitted: it reaches a resource, a texture, arrayLength or num_workgroups (DXIL X3)
=== shader acid_mip ===
; not emitted: it reaches a resource, a texture, arrayLength or num_workgroups (DXIL X3)
=== shader tri ===
; entry vs (vertex)
define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %2 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %2, align 4
  %3 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %3, align 4
  %4 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 1, float* %4, align 4
  %5 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %5, align 4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 1, float* %7, align 4
  %8 = call i32 @dx.op.binary.i32(i32 40, i32 %1, i32 2)
  %9 = mul i32 %8, 2
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %9
  %11 = load float, float* %10, align 4
  %12 = mul i32 %8, 2
  %13 = add i32 %12, 1
  %14 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %13
  %15 = load float, float* %14, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %11)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!27}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = !"SV_VertexID"
!11 = i8 5
!12 = i8 1
!13 = !{!1}
!14 = i8 0
!15 = !{!1, !10, !11, !12, !13, !14, !0, !12, !1, !14, !9}
!16 = !{!15}
!17 = i32 15
!18 = !{!8, !17}
!19 = !"SV_Position"
!20 = i8 9
!21 = i8 3
!22 = i8 4
!23 = !{!1, !19, !20, !21, !13, !22, !0, !22, !1, !14, !18}
!24 = !{!23}
!25 = !{!16, !24, null}
!26 = void ()* @vs
!27 = !{!26, !5, !25, null, null}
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
; not emitted: it reaches a resource, a texture, arrayLength or num_workgroups (DXIL X3)
=== shader compute_round_trip ===
; not emitted: it reaches a resource, a texture, arrayLength or num_workgroups (DXIL X3)
=== shader storage_r32float ===
; not emitted: it reaches a resource, a texture, arrayLength or num_workgroups (DXIL X3)
=== shader storage_r8unorm ===
; not emitted: it reaches a resource, a texture, arrayLength or num_workgroups (DXIL X3)
=== shader msaa ===
; entry vs (vertex)
define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = alloca [6 x float], align 4
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %4 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %4, align 4
  %5 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %5, align 4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 0
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 1
  store float -1, float* %11, align 4
  %12 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 2
  store float 3, float* %12, align 4
  %13 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 3
  store float -1, float* %13, align 4
  %14 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 4
  store float -1, float* %14, align 4
  %15 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 5
  store float 3, float* %15, align 4
  %16 = icmp eq i32 %3, 0
  br i1 %16, label bb1, label bb2
bb1:
  %17 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 2)
  %18 = mul i32 %17, 2
  %19 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %18
  %20 = load float, float* %19, align 4
  %21 = mul i32 %17, 2
  %22 = add i32 %21, 1
  %23 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %22
  %24 = load float, float* %23, align 4
  br label bb3
bb2:
  %25 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 2)
  %26 = mul i32 %25, 2
  %27 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %26
  %28 = load float, float* %27, align 4
  %29 = mul i32 %25, 2
  %30 = add i32 %29, 1
  %31 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %30
  %32 = load float, float* %31, align 4
  br label bb3
bb3:
  %33 = phi float [ %20, bb1 ], [ %28, bb2 ]
  %34 = phi float [ %24, bb1 ], [ %32, bb2 ]
  %35 = phi float [ 0.3, bb1 ], [ 0.7, bb2 ]
  %36 = phi float [ 1, bb1 ], [ 0, bb2 ]
  %37 = phi float [ 0, bb1 ], [ 1, bb2 ]
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %33)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %34)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %35)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %36)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %37)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 3, float 1)
  ret void
}

declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!32}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = !"SV_VertexID"
!11 = i8 5
!12 = i8 1
!13 = !{!1}
!14 = i8 0
!15 = !{!1, !10, !11, !12, !13, !14, !0, !12, !1, !14, !9}
!16 = !"SV_InstanceID"
!17 = i8 2
!18 = !{!0, !16, !11, !17, !13, !14, !0, !12, !0, !14, !9}
!19 = !{!15, !18}
!20 = i32 15
!21 = !{!8, !20}
!22 = !"SV_Position"
!23 = i8 9
!24 = i8 3
!25 = i8 4
!26 = !{!1, !22, !23, !24, !13, !25, !0, !25, !1, !14, !21}
!27 = !"LOC"
!28 = !{!0, !27, !23, !14, !13, !17, !0, !25, !0, !14, !21}
!29 = !{!26, !28}
!30 = !{!19, !29, null}
!31 = void ()* @vs
!32 = !{!31, !5, !30, null, null}
; entry fs (fragment)
define void @fs() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %6 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 2, i32 undef)
  %7 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 3, i32 undef)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %4)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %7)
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
define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = alloca [6 x float], align 4
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %4 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %4, align 4
  %5 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %5, align 4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 0
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 1
  store float -1, float* %11, align 4
  %12 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 2
  store float 3, float* %12, align 4
  %13 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 3
  store float -1, float* %13, align 4
  %14 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 4
  store float -1, float* %14, align 4
  %15 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 5
  store float 3, float* %15, align 4
  %16 = icmp eq i32 %3, 0
  br i1 %16, label bb1, label bb2
bb1:
  %17 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 2)
  %18 = mul i32 %17, 2
  %19 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %18
  %20 = load float, float* %19, align 4
  %21 = mul i32 %17, 2
  %22 = add i32 %21, 1
  %23 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %22
  %24 = load float, float* %23, align 4
  br label bb3
bb2:
  %25 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 2)
  %26 = mul i32 %25, 2
  %27 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %26
  %28 = load float, float* %27, align 4
  %29 = mul i32 %25, 2
  %30 = add i32 %29, 1
  %31 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %30
  %32 = load float, float* %31, align 4
  br label bb3
bb3:
  %33 = phi float [ %20, bb1 ], [ %28, bb2 ]
  %34 = phi float [ %24, bb1 ], [ %32, bb2 ]
  %35 = phi float [ 0.7, bb1 ], [ 0.3, bb2 ]
  %36 = phi float [ 1, bb1 ], [ 0, bb2 ]
  %37 = phi float [ 0, bb1 ], [ 1, bb2 ]
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %33)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %34)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %35)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %36)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %37)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 3, float 1)
  ret void
}

declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!32}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = !"SV_VertexID"
!11 = i8 5
!12 = i8 1
!13 = !{!1}
!14 = i8 0
!15 = !{!1, !10, !11, !12, !13, !14, !0, !12, !1, !14, !9}
!16 = !"SV_InstanceID"
!17 = i8 2
!18 = !{!0, !16, !11, !17, !13, !14, !0, !12, !0, !14, !9}
!19 = !{!15, !18}
!20 = i32 15
!21 = !{!8, !20}
!22 = !"SV_Position"
!23 = i8 9
!24 = i8 3
!25 = i8 4
!26 = !{!1, !22, !23, !24, !13, !25, !0, !25, !1, !14, !21}
!27 = !"LOC"
!28 = !{!0, !27, !23, !14, !13, !17, !0, !25, !0, !14, !21}
!29 = !{!26, !28}
!30 = !{!19, !29, null}
!31 = void ()* @vs
!32 = !{!31, !5, !30, null, null}
; entry fs (fragment)
define void @fs() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %6 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 2, i32 undef)
  %7 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 3, i32 undef)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %4)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %7)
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
define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = alloca [6 x float], align 4
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %4 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float -1, float* %4, align 4
  %5 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float -1, float* %5, align 4
  %6 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float 1, float* %6, align 4
  %7 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -1, float* %7, align 4
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float -1, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float 1, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 0
  store float -1, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 1
  store float -1, float* %11, align 4
  %12 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 2
  store float 3, float* %12, align 4
  %13 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 3
  store float -1, float* %13, align 4
  %14 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 4
  store float -1, float* %14, align 4
  %15 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 5
  store float 3, float* %15, align 4
  %16 = icmp eq i32 %3, 0
  br i1 %16, label bb1, label bb2
bb1:
  %17 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 2)
  %18 = mul i32 %17, 2
  %19 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %18
  %20 = load float, float* %19, align 4
  %21 = mul i32 %17, 2
  %22 = add i32 %21, 1
  %23 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %22
  %24 = load float, float* %23, align 4
  br label bb3
bb2:
  %25 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 2)
  %26 = mul i32 %25, 2
  %27 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %26
  %28 = load float, float* %27, align 4
  %29 = mul i32 %25, 2
  %30 = add i32 %29, 1
  %31 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %30
  %32 = load float, float* %31, align 4
  br label bb3
bb3:
  %33 = phi float [ %20, bb1 ], [ %28, bb2 ]
  %34 = phi float [ %24, bb1 ], [ %32, bb2 ]
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %33)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %34)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0.5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!30}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = !"SV_VertexID"
!11 = i8 5
!12 = i8 1
!13 = !{!1}
!14 = i8 0
!15 = !{!1, !10, !11, !12, !13, !14, !0, !12, !1, !14, !9}
!16 = !"SV_InstanceID"
!17 = i8 2
!18 = !{!0, !16, !11, !17, !13, !14, !0, !12, !0, !14, !9}
!19 = !{!15, !18}
!20 = i32 15
!21 = !{!8, !20}
!22 = !"SV_Position"
!23 = i8 9
!24 = i8 3
!25 = i8 4
!26 = !{!1, !22, !23, !24, !13, !25, !0, !25, !1, !14, !21}
!27 = !{!26}
!28 = !{!19, !27, null}
!29 = void ()* @vs
!30 = !{!29, !5, !28, null, null}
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
define void @vs() {
bb0:
  %0 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!27}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = !"SV_VertexID"
!11 = i8 5
!12 = i8 1
!13 = !{!1}
!14 = i8 0
!15 = !{!1, !10, !11, !12, !13, !14, !0, !12, !1, !14, !9}
!16 = !{!15}
!17 = i32 15
!18 = !{!8, !17}
!19 = !"SV_Position"
!20 = i8 9
!21 = i8 3
!22 = i8 4
!23 = !{!1, !19, !20, !21, !13, !22, !0, !22, !1, !14, !18}
!24 = !{!23}
!25 = !{!16, !24, null}
!26 = void ()* @vs
!27 = !{!26, !5, !25, null, null}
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
