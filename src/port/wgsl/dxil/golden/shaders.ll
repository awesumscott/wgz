=== shader acid_instanced_quads ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [16 x float], align 4
  %1 = alloca [16 x float], align 4
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %3 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %4 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %2, i32 0)
  %5 = extractvalue %dx.types.CBufRet.i32 %4, 0
  %6 = add i32 %3, %5
  %7 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %8 = extractvalue %dx.types.CBufRet.i32 %4, 1
  %9 = add i32 %7, %8
  %10 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 0
  store float -1, float* %10, align 4
  %11 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 1
  store float -1, float* %11, align 4
  %12 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 2
  store float 0, float* %12, align 4
  %13 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 3
  store float 0, float* %13, align 4
  %14 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 4
  store float 0, float* %14, align 4
  %15 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 5
  store float -1, float* %15, align 4
  %16 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 6
  store float 1, float* %16, align 4
  %17 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 7
  store float 0, float* %17, align 4
  %18 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 8
  store float -1, float* %18, align 4
  %19 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 9
  store float 0, float* %19, align 4
  %20 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 10
  store float 0, float* %20, align 4
  %21 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 11
  store float 1, float* %21, align 4
  %22 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 12
  store float -0.5, float* %22, align 4
  %23 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 13
  store float -0.5, float* %23, align 4
  %24 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 14
  store float 0.5, float* %24, align 4
  %25 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 15
  store float 0.5, float* %25, align 4
  %26 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 0
  store float 1, float* %26, align 4
  %27 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 1
  store float 0.2, float* %27, align 4
  %28 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 2
  store float 0, float* %28, align 4
  %29 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 3
  store float 1, float* %29, align 4
  %30 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 4
  store float 0, float* %30, align 4
  %31 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 5
  store float 0.6, float* %31, align 4
  %32 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 6
  store float 0.2, float* %32, align 4
  %33 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 7
  store float 1, float* %33, align 4
  %34 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 8
  store float 0.4, float* %34, align 4
  %35 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 9
  store float 0, float* %35, align 4
  %36 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 10
  store float 0.8, float* %36, align 4
  %37 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 11
  store float 1, float* %37, align 4
  %38 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 12
  store float 1, float* %38, align 4
  %39 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 13
  store float 1, float* %39, align 4
  %40 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 14
  store float 0.2, float* %40, align 4
  %41 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 15
  store float 1, float* %41, align 4
  %42 = call i32 @dx.op.binary.i32(i32 40, i32 %9, i32 3)
  %43 = mul i32 %42, 4
  %44 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 %43
  %45 = load float, float* %44, align 4
  %46 = mul i32 %42, 4
  %47 = add i32 %46, 1
  %48 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 %47
  %49 = load float, float* %48, align 4
  %50 = mul i32 %42, 4
  %51 = add i32 %50, 2
  %52 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 %51
  %53 = load float, float* %52, align 4
  %54 = mul i32 %42, 4
  %55 = add i32 %54, 3
  %56 = getelementptr [16 x float], [16 x float]* %0, i32 0, i32 %55
  %57 = load float, float* %56, align 4
  %58 = icmp eq i32 %6, 1
  %59 = xor i1 %58, true
  br i1 %59, label bb1, label bb2
bb1:
  %60 = icmp eq i32 %6, 2
  br label bb2
bb2:
  %61 = phi i1 [ %58, bb0 ], [ %60, bb1 ]
  %62 = xor i1 %61, true
  br i1 %62, label bb3, label bb4
bb3:
  %63 = icmp eq i32 %6, 4
  br label bb4
bb4:
  %64 = phi i1 [ %61, bb2 ], [ %63, bb3 ]
  %65 = select i1 %64, float %53, float %45
  %66 = icmp eq i32 %6, 2
  %67 = xor i1 %66, true
  br i1 %67, label bb5, label bb6
bb5:
  %68 = icmp eq i32 %6, 4
  br label bb6
bb6:
  %69 = phi i1 [ %66, bb4 ], [ %68, bb5 ]
  %70 = xor i1 %69, true
  br i1 %70, label bb7, label bb8
bb7:
  %71 = icmp eq i32 %6, 5
  br label bb8
bb8:
  %72 = phi i1 [ %69, bb6 ], [ %71, bb7 ]
  %73 = select i1 %72, float %57, float %49
  %74 = call i32 @dx.op.binary.i32(i32 40, i32 %9, i32 3)
  %75 = mul i32 %74, 4
  %76 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 %75
  %77 = load float, float* %76, align 4
  %78 = mul i32 %74, 4
  %79 = add i32 %78, 1
  %80 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 %79
  %81 = load float, float* %80, align 4
  %82 = mul i32 %74, 4
  %83 = add i32 %82, 2
  %84 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 %83
  %85 = load float, float* %84, align 4
  %86 = mul i32 %74, 4
  %87 = add i32 %86, 3
  %88 = getelementptr [16 x float], [16 x float]* %1, i32 0, i32 %87
  %89 = load float, float* %88, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %65)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %73)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %77)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float %81)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %85)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 3, float %89)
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
!35 = !{!0, !34, !30, !21, !20, !19, !0, !32, !0, !21, !28}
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
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %1)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %2)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %3)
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
!11 = !"LOC"
!12 = i8 9
!13 = i8 0
!14 = !{!1}
!15 = i8 1
!16 = i8 4
!17 = !{!1, !11, !12, !13, !14, !15, !0, !16, !0, !13, !10}
!18 = !{!17}
!19 = !"SV_Target"
!20 = i8 16
!21 = !{!1, !19, !12, !20, !14, !13, !0, !16, !1, !13, !10}
!22 = !{!21}
!23 = !{!18, !22, null}
!24 = void ()* @fs
!25 = !"fs"
!26 = !{!24, !25, !23, null, null}
=== shader acid_quads_immediate ===
; entry vs (vertex)
%cbuffer.q = type { [2 x <4 x i32>] }
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }
%dx.types.CBufRet.f32 = type { float, float, float, float }

define void @vs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 1, i32 1, i1 false)
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %0, i32 0)
  %4 = extractvalue %dx.types.CBufRet.i32 %3, 0
  %5 = add i32 %2, %4
  %6 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %1, i32 0)
  %7 = extractvalue %dx.types.CBufRet.f32 %6, 0
  %8 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %1, i32 0)
  %9 = extractvalue %dx.types.CBufRet.f32 %8, 2
  %10 = icmp eq i32 %5, 1
  %11 = xor i1 %10, true
  br i1 %11, label bb1, label bb2
bb1:
  %12 = icmp eq i32 %5, 2
  br label bb2
bb2:
  %13 = phi i1 [ %10, bb0 ], [ %12, bb1 ]
  %14 = xor i1 %13, true
  br i1 %14, label bb3, label bb4
bb3:
  %15 = icmp eq i32 %5, 4
  br label bb4
bb4:
  %16 = phi i1 [ %13, bb2 ], [ %15, bb3 ]
  %17 = select i1 %16, float %9, float %7
  %18 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %1, i32 0)
  %19 = extractvalue %dx.types.CBufRet.f32 %18, 1
  %20 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %1, i32 0)
  %21 = extractvalue %dx.types.CBufRet.f32 %20, 3
  %22 = icmp eq i32 %5, 2
  %23 = xor i1 %22, true
  br i1 %23, label bb5, label bb6
bb5:
  %24 = icmp eq i32 %5, 4
  br label bb6
bb6:
  %25 = phi i1 [ %22, bb4 ], [ %24, bb5 ]
  %26 = xor i1 %25, true
  br i1 %26, label bb7, label bb8
bb7:
  %27 = icmp eq i32 %5, 5
  br label bb8
bb8:
  %28 = phi i1 [ %25, bb6 ], [ %27, bb7 ]
  %29 = select i1 %28, float %21, float %19
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %17)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %29)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32, %dx.types.Handle, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!18}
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
!13 = %cbuffer.q* undef
!14 = !"q"
!15 = i32 32
!16 = !{!0, !13, !14, !11, !0, !0, !15, null}
!17 = !{!12, !16}
!18 = !{null, null, !17, null}
!19 = i32 3
!20 = !{!19, !0}
!21 = !"SV_VertexID"
!22 = i8 5
!23 = i8 1
!24 = !{!1}
!25 = i8 0
!26 = !{!1, !21, !22, !23, !24, !25, !0, !23, !1, !25, !20}
!27 = !{!26}
!28 = i32 15
!29 = !{!19, !28}
!30 = !"SV_Position"
!31 = i8 9
!32 = i8 3
!33 = i8 4
!34 = !{!1, !30, !31, !32, !24, !33, !0, !33, !1, !25, !29}
!35 = !{!34}
!36 = !{!27, !35, null}
!37 = void ()* @vs
!38 = !{!37, !5, !36, !18, null}
; entry fs (fragment)
%cbuffer.q = type { [2 x <4 x i32>] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.f32 = type { float, float, float, float }

define void @fs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 1, i1 false)
  %1 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 1)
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
!dx.resources = !{!15}
!dx.entryPoints = !{!30}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %cbuffer.q* undef
!10 = !"q"
!11 = i32 8
!12 = i32 32
!13 = !{!1, !9, !10, !11, !0, !0, !12, null}
!14 = !{!13}
!15 = !{null, null, !14, null}
!16 = i32 3
!17 = i32 15
!18 = !{!16, !17}
!19 = !"SV_Target"
!20 = i8 9
!21 = i8 16
!22 = !{!1}
!23 = i8 0
!24 = i8 4
!25 = !{!1, !19, !20, !21, !22, !23, !0, !24, !1, !23, !18}
!26 = !{!25}
!27 = !{null, !26, null}
!28 = void ()* @fs
!29 = !"fs"
!30 = !{!28, !29, !27, !15, null}
=== shader acid_quads_uniform ===
; entry vs (vertex)
%cbuffer.q = type { [2 x <4 x i32>] }
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }
%dx.types.CBufRet.f32 = type { float, float, float, float }

define void @vs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 1, i32 0, i1 false)
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %3 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %1, i32 0)
  %4 = extractvalue %dx.types.CBufRet.i32 %3, 0
  %5 = add i32 %2, %4
  %6 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)
  %7 = extractvalue %dx.types.CBufRet.f32 %6, 0
  %8 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)
  %9 = extractvalue %dx.types.CBufRet.f32 %8, 2
  %10 = icmp eq i32 %5, 1
  %11 = xor i1 %10, true
  br i1 %11, label bb1, label bb2
bb1:
  %12 = icmp eq i32 %5, 2
  br label bb2
bb2:
  %13 = phi i1 [ %10, bb0 ], [ %12, bb1 ]
  %14 = xor i1 %13, true
  br i1 %14, label bb3, label bb4
bb3:
  %15 = icmp eq i32 %5, 4
  br label bb4
bb4:
  %16 = phi i1 [ %13, bb2 ], [ %15, bb3 ]
  %17 = select i1 %16, float %9, float %7
  %18 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)
  %19 = extractvalue %dx.types.CBufRet.f32 %18, 1
  %20 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)
  %21 = extractvalue %dx.types.CBufRet.f32 %20, 3
  %22 = icmp eq i32 %5, 2
  %23 = xor i1 %22, true
  br i1 %23, label bb5, label bb6
bb5:
  %24 = icmp eq i32 %5, 4
  br label bb6
bb6:
  %25 = phi i1 [ %22, bb4 ], [ %24, bb5 ]
  %26 = xor i1 %25, true
  br i1 %26, label bb7, label bb8
bb7:
  %27 = icmp eq i32 %5, 5
  br label bb8
bb8:
  %28 = phi i1 [ %25, bb6 ], [ %27, bb7 ]
  %29 = select i1 %28, float %21, float %19
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %17)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %29)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32, %dx.types.Handle, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!18}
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
!9 = %cbuffer.q* undef
!10 = !"q"
!11 = i32 32
!12 = !{!1, !9, !10, !1, !1, !0, !11, null}
!13 = %wgz.system* undef
!14 = !"wgz.system"
!15 = i32 8
!16 = !{!0, !13, !14, !15, !1, !0, !15, null}
!17 = !{!12, !16}
!18 = !{null, null, !17, null}
!19 = i32 3
!20 = !{!19, !0}
!21 = !"SV_VertexID"
!22 = i8 5
!23 = i8 1
!24 = !{!1}
!25 = i8 0
!26 = !{!1, !21, !22, !23, !24, !25, !0, !23, !1, !25, !20}
!27 = !{!26}
!28 = i32 15
!29 = !{!19, !28}
!30 = !"SV_Position"
!31 = i8 9
!32 = i8 3
!33 = i8 4
!34 = !{!1, !30, !31, !32, !24, !33, !0, !33, !1, !25, !29}
!35 = !{!34}
!36 = !{!27, !35, null}
!37 = void ()* @vs
!38 = !{!37, !5, !36, !18, null}
; entry fs (fragment)
%cbuffer.q = type { [2 x <4 x i32>] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.f32 = type { float, float, float, float }

define void @fs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 1)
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
!9 = %cbuffer.q* undef
!10 = !"q"
!11 = i32 32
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
=== shader acid_depth_unclipped ===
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
  store float -0.25, float* %16, align 4
  %17 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 1
  store float -1, float* %17, align 4
  %18 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 2
  store float 1, float* %18, align 4
  %19 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 3
  store float -1, float* %19, align 4
  %20 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 4
  store float 1, float* %20, align 4
  %21 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 5
  store float 1, float* %21, align 4
  %22 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %23 = mul i32 %22, 2
  %24 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %23
  %25 = load float, float* %24, align 4
  %26 = mul i32 %22, 2
  %27 = add i32 %26, 1
  %28 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %27
  %29 = load float, float* %28, align 4
  %30 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %31 = mul i32 %30, 2
  %32 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %31
  %33 = load float, float* %32, align 4
  %34 = mul i32 %30, 2
  %35 = add i32 %34, 1
  %36 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %35
  %37 = load float, float* %36, align 4
  %38 = icmp eq i32 %9, 0
  %39 = select i1 %38, float %33, float %25
  %40 = select i1 %38, float %37, float %29
  %41 = icmp eq i32 %9, 0
  %42 = select i1 %41, float -0.5, float 1.5
  %43 = icmp eq i32 %9, 0
  %44 = select i1 %43, float 0.2, float 1
  %45 = select i1 %43, float 0.8, float 0.2
  %46 = select i1 %43, float 0.4, float 0.2
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %39)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %40)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %42)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %44)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float %45)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %46)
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
!35 = !{!0, !34, !30, !21, !20, !19, !0, !32, !0, !21, !28}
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
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %1)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %2)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %3)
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
!11 = !"LOC"
!12 = i8 9
!13 = i8 0
!14 = !{!1}
!15 = i8 1
!16 = i8 4
!17 = !{!1, !11, !12, !13, !14, !15, !0, !16, !0, !13, !10}
!18 = !{!17}
!19 = !"SV_Target"
!20 = i8 16
!21 = !{!1, !19, !12, !20, !14, !13, !0, !16, !1, !13, !10}
!22 = !{!21}
!23 = !{!18, !22, null}
!24 = void ()* @fs
!25 = !"fs"
!26 = !{!24, !25, !23, null, null}
=== shader acid_depth_clamped ===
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
  store float -0.25, float* %16, align 4
  %17 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 1
  store float -1, float* %17, align 4
  %18 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 2
  store float 1, float* %18, align 4
  %19 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 3
  store float -1, float* %19, align 4
  %20 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 4
  store float 1, float* %20, align 4
  %21 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 5
  store float 1, float* %21, align 4
  %22 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %23 = mul i32 %22, 2
  %24 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %23
  %25 = load float, float* %24, align 4
  %26 = mul i32 %22, 2
  %27 = add i32 %26, 1
  %28 = getelementptr [6 x float], [6 x float]* %1, i32 0, i32 %27
  %29 = load float, float* %28, align 4
  %30 = call i32 @dx.op.binary.i32(i32 40, i32 %6, i32 2)
  %31 = mul i32 %30, 2
  %32 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %31
  %33 = load float, float* %32, align 4
  %34 = mul i32 %30, 2
  %35 = add i32 %34, 1
  %36 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %35
  %37 = load float, float* %36, align 4
  %38 = icmp eq i32 %9, 0
  %39 = select i1 %38, float %33, float %25
  %40 = select i1 %38, float %37, float %29
  %41 = icmp eq i32 %9, 0
  %42 = select i1 %41, float 0, float 1
  %43 = icmp eq i32 %9, 0
  %44 = select i1 %43, float 0.2, float 1
  %45 = select i1 %43, float 0.8, float 0.2
  %46 = select i1 %43, float 0.4, float 0.2
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %39)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %40)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %42)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %44)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float %45)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %46)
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
!35 = !{!0, !34, !30, !21, !20, !19, !0, !32, !0, !21, !28}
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
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %1)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %2)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %3)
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
!11 = !"LOC"
!12 = i8 9
!13 = i8 0
!14 = !{!1}
!15 = i8 1
!16 = i8 4
!17 = !{!1, !11, !12, !13, !14, !15, !0, !16, !0, !13, !10}
!18 = !{!17}
!19 = !"SV_Target"
!20 = i8 16
!21 = !{!1, !19, !12, !20, !14, !13, !0, !16, !1, !13, !10}
!22 = !{!21}
!23 = !{!18, !22, null}
!24 = void ()* @fs
!25 = !"fs"
!26 = !{!24, !25, !23, null, null}
=== shader acid_clip_distances ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = alloca [4 x float], align 4
  %1 = alloca [4 x float], align 4
  %2 = alloca [2 x float], align 4
  %3 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %4 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %5 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %3, i32 0)
  %6 = extractvalue %dx.types.CBufRet.i32 %5, 0
  %7 = add i32 %4, %6
  %8 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %9 = extractvalue %dx.types.CBufRet.i32 %5, 1
  %10 = add i32 %8, %9
  %11 = icmp eq i32 %10, 0
  %12 = select i1 %11, float -1, float 0
  %13 = fadd float %12, 1
  %14 = icmp eq i32 %7, 1
  %15 = xor i1 %14, true
  br i1 %15, label bb1, label bb2
bb1:
  %16 = icmp eq i32 %7, 2
  br label bb2
bb2:
  %17 = phi i1 [ %14, bb0 ], [ %16, bb1 ]
  %18 = xor i1 %17, true
  br i1 %18, label bb3, label bb4
bb3:
  %19 = icmp eq i32 %7, 4
  br label bb4
bb4:
  %20 = phi i1 [ %17, bb2 ], [ %19, bb3 ]
  %21 = select i1 %20, float %13, float %12
  %22 = icmp eq i32 %7, 2
  %23 = xor i1 %22, true
  br i1 %23, label bb5, label bb6
bb5:
  %24 = icmp eq i32 %7, 4
  br label bb6
bb6:
  %25 = phi i1 [ %22, bb4 ], [ %24, bb5 ]
  %26 = xor i1 %25, true
  br i1 %26, label bb7, label bb8
bb7:
  %27 = icmp eq i32 %7, 5
  br label bb8
bb8:
  %28 = phi i1 [ %25, bb6 ], [ %27, bb7 ]
  %29 = select i1 %28, float 1, float -1
  %30 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 0
  store float 0, float* %30, align 4
  %31 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 1
  store float 0, float* %31, align 4
  %32 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 2
  store float 0, float* %32, align 4
  %33 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 3
  store float 0, float* %33, align 4
  %34 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 0
  store float 0, float* %34, align 4
  %35 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 1
  store float 0, float* %35, align 4
  %36 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 2
  store float 0, float* %36, align 4
  %37 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 3
  store float 0, float* %37, align 4
  %38 = getelementptr [2 x float], [2 x float]* %2, i32 0, i32 0
  store float 0, float* %38, align 4
  %39 = getelementptr [2 x float], [2 x float]* %2, i32 0, i32 1
  store float 0, float* %39, align 4
  %40 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 0
  store float %21, float* %40, align 4
  %41 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 1
  store float %29, float* %41, align 4
  %42 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 2
  store float 0, float* %42, align 4
  %43 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 3
  store float 1, float* %43, align 4
  %44 = icmp eq i32 %10, 0
  %45 = select i1 %44, float 0.2, float 1
  %46 = select i1 %44, float 0.4, float 0.6
  %47 = select i1 %44, float 1, float 0
  %48 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 0
  store float %45, float* %48, align 4
  %49 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 1
  store float %46, float* %49, align 4
  %50 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 2
  store float %47, float* %50, align 4
  %51 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 3
  store float 1, float* %51, align 4
  %52 = fadd float %21, 0.25
  %53 = getelementptr [2 x float], [2 x float]* %2, i32 0, i32 0
  store float %52, float* %53, align 4
  %54 = fsub float 0.5, %29
  %55 = getelementptr [2 x float], [2 x float]* %2, i32 0, i32 1
  store float %54, float* %55, align 4
  %56 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 0
  %57 = load float, float* %56, align 4
  %58 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 1
  %59 = load float, float* %58, align 4
  %60 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 2
  %61 = load float, float* %60, align 4
  %62 = getelementptr [4 x float], [4 x float]* %0, i32 0, i32 3
  %63 = load float, float* %62, align 4
  %64 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 0
  %65 = load float, float* %64, align 4
  %66 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 1
  %67 = load float, float* %66, align 4
  %68 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 2
  %69 = load float, float* %68, align 4
  %70 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 3
  %71 = load float, float* %70, align 4
  %72 = getelementptr [2 x float], [2 x float]* %2, i32 0, i32 0
  %73 = load float, float* %72, align 4
  %74 = getelementptr [2 x float], [2 x float]* %2, i32 0, i32 1
  %75 = load float, float* %74, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %57)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %59)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %61)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %63)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %65)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float %67)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %69)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 3, float %71)
  call void @dx.op.storeOutput.f32(i32 5, i32 2, i32 0, i8 0, float %73)
  call void @dx.op.storeOutput.f32(i32 5, i32 2, i32 0, i8 1, float %75)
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
!dx.entryPoints = !{!45}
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
!35 = !{!0, !34, !30, !21, !20, !19, !0, !32, !0, !21, !28}
!36 = !{!15, !15}
!37 = i32 2
!38 = !"SV_ClipDistance"
!39 = i8 6
!40 = i32 18
!41 = !{!37, !38, !30, !39, !20, !24, !0, !24, !40, !21, !36}
!42 = !{!33, !35, !41}
!43 = !{!26, !42, null}
!44 = void ()* @vs
!45 = !{!44, !5, !43, !14, null}
; entry fs (fragment)
define void @fs() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %1)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %2)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %3)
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
!11 = !"LOC"
!12 = i8 9
!13 = i8 0
!14 = !{!1}
!15 = i8 1
!16 = i8 4
!17 = !{!1, !11, !12, !13, !14, !15, !0, !16, !0, !13, !10}
!18 = !{!17}
!19 = !"SV_Target"
!20 = i8 16
!21 = !{!1, !19, !12, !20, !14, !13, !0, !16, !1, !13, !10}
!22 = !{!21}
!23 = !{!18, !22, null}
!24 = void ()* @fs
!25 = !"fs"
!26 = !{!24, !25, !23, null, null}
=== shader acid_clip_discard ===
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
  %5 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %6 = extractvalue %dx.types.CBufRet.i32 %2, 1
  %7 = add i32 %5, %6
  %8 = icmp eq i32 %7, 0
  %9 = select i1 %8, float -1, float 0
  %10 = fadd float %9, 1
  %11 = icmp eq i32 %4, 1
  %12 = xor i1 %11, true
  br i1 %12, label bb1, label bb2
bb1:
  %13 = icmp eq i32 %4, 2
  br label bb2
bb2:
  %14 = phi i1 [ %11, bb0 ], [ %13, bb1 ]
  %15 = xor i1 %14, true
  br i1 %15, label bb3, label bb4
bb3:
  %16 = icmp eq i32 %4, 4
  br label bb4
bb4:
  %17 = phi i1 [ %14, bb2 ], [ %16, bb3 ]
  %18 = select i1 %17, float %10, float %9
  %19 = icmp eq i32 %4, 2
  %20 = xor i1 %19, true
  br i1 %20, label bb5, label bb6
bb5:
  %21 = icmp eq i32 %4, 4
  br label bb6
bb6:
  %22 = phi i1 [ %19, bb4 ], [ %21, bb5 ]
  %23 = xor i1 %22, true
  br i1 %23, label bb7, label bb8
bb7:
  %24 = icmp eq i32 %4, 5
  br label bb8
bb8:
  %25 = phi i1 [ %22, bb6 ], [ %24, bb7 ]
  %26 = select i1 %25, float 1, float -1
  %27 = icmp eq i32 %7, 0
  %28 = select i1 %27, float 0.2, float 1
  %29 = select i1 %27, float 0.4, float 0.6
  %30 = select i1 %27, float 1, float 0
  %31 = fadd float %18, 0.25
  %32 = fsub float 0.5, %26
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %18)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %26)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %28)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float %29)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %30)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 2, i32 0, i8 0, float %31)
  call void @dx.op.storeOutput.f32(i32 5, i32 2, i32 0, i8 1, float %32)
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
!dx.entryPoints = !{!43}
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
!35 = !{!0, !34, !30, !21, !20, !19, !0, !32, !0, !21, !28}
!36 = !{!15, !15}
!37 = i32 2
!38 = !{!0}
!39 = !{!37, !34, !30, !21, !38, !24, !0, !24, !37, !21, !36}
!40 = !{!33, !35, !39}
!41 = !{!26, !40, null}
!42 = void ()* @vs
!43 = !{!42, !5, !41, !14, null}
; entry fs (fragment)
define void @fs() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %6 = fcmp olt float %4, 0
  %7 = xor i1 %6, true
  br i1 %7, label bb1, label bb2
bb1:
  %8 = fcmp olt float %5, 0
  br label bb2
bb2:
  %9 = phi i1 [ %6, bb0 ], [ %8, bb1 ]
  br i1 %9, label bb3, label bb4
bb3:
  call void @dx.op.discard(i32 82, i1 true)
  br label bb4
bb4:
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %1)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %2)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %3)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare void @dx.op.discard(i32, i1) #1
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
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = i32 15
!10 = !{!8, !9}
!11 = !"LOC"
!12 = i8 9
!13 = i8 0
!14 = !{!1}
!15 = i8 1
!16 = i8 4
!17 = !{!1, !11, !12, !13, !14, !15, !0, !16, !0, !13, !10}
!18 = !{!8, !8}
!19 = !{!0}
!20 = i8 2
!21 = i32 2
!22 = !{!0, !11, !12, !13, !19, !20, !0, !20, !21, !13, !18}
!23 = !{!17, !22}
!24 = !"SV_Target"
!25 = i8 16
!26 = !{!1, !24, !12, !25, !14, !13, !0, !16, !1, !13, !10}
!27 = !{!26}
!28 = !{!23, !27, null}
!29 = void ()* @fs
!30 = !"fs"
!31 = !{!29, !30, !28, null, null}
=== shader acid_dual_source ===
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
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = fcmp oeq float %0, %0
  %6 = fcmp oeq float %1, %1
  %7 = select i1 %5, float %0, float 0
  %8 = select i1 %6, float %1, float 0
  %9 = call float @dx.op.binary.f32(i32 35, float %7, float 0)
  %10 = call float @dx.op.binary.f32(i32 36, float %9, float 4294967000)
  %11 = call float @dx.op.binary.f32(i32 35, float %8, float 0)
  %12 = call float @dx.op.binary.f32(i32 36, float %11, float 4294967000)
  %13 = fptoui float %10 to i32
  %14 = fptoui float %12 to i32
  %15 = fcmp oge float %7, 4294967300
  %16 = fcmp oge float %8, 4294967300
  %17 = select i1 %15, i32 -1, i32 %13
  %18 = select i1 %16, i32 -1, i32 %14
  %19 = udiv i32 %17, 4
  %20 = udiv i32 %18, 4
  %21 = urem i32 %19, 2
  %22 = uitofp i32 %21 to float
  %23 = urem i32 %20, 2
  %24 = uitofp i32 %23 to float
  %25 = add i32 %19, %20
  %26 = urem i32 %25, 2
  %27 = uitofp i32 %26 to float
  %28 = fmul float 0.8, %22
  %29 = fmul float 0.2, %24
  %30 = fmul float 0.6, %27
  %31 = fmul float 1, 1
  %32 = fcmp oeq float %0, %0
  %33 = fcmp oeq float %1, %1
  %34 = select i1 %32, float %0, float 0
  %35 = select i1 %33, float %1, float 0
  %36 = call float @dx.op.binary.f32(i32 35, float %34, float 0)
  %37 = call float @dx.op.binary.f32(i32 36, float %36, float 4294967000)
  %38 = call float @dx.op.binary.f32(i32 35, float %35, float 0)
  %39 = call float @dx.op.binary.f32(i32 36, float %38, float 4294967000)
  %40 = fptoui float %37 to i32
  %41 = fptoui float %39 to i32
  %42 = fcmp oge float %34, 4294967300
  %43 = fcmp oge float %35, 4294967300
  %44 = select i1 %42, i32 -1, i32 %40
  %45 = select i1 %43, i32 -1, i32 %41
  %46 = udiv i32 %44, 4
  %47 = udiv i32 %45, 4
  %48 = urem i32 %46, 2
  %49 = uitofp i32 %48 to float
  %50 = urem i32 %47, 2
  %51 = uitofp i32 %50 to float
  %52 = add i32 %46, %47
  %53 = urem i32 %52, 2
  %54 = uitofp i32 %53 to float
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %28)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %29)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %30)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %31)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %49)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float %51)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %54)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 3, float 1)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare float @dx.op.binary.f32(i32, float, float) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!28}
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
!22 = !{!0}
!23 = !{!0, !19, !12, !20, !22, !16, !0, !15, !0, !16, !10}
!24 = !{!21, !23}
!25 = !{!18, !24, null}
!26 = void ()* @fs
!27 = !"fs"
!28 = !{!26, !27, !25, null, null}
=== shader acid_dual_two_draws ===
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
; entry fs_keep (fragment)
define void @fs_keep() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = fcmp oeq float %0, %0
  %6 = fcmp oeq float %1, %1
  %7 = select i1 %5, float %0, float 0
  %8 = select i1 %6, float %1, float 0
  %9 = call float @dx.op.binary.f32(i32 35, float %7, float 0)
  %10 = call float @dx.op.binary.f32(i32 36, float %9, float 4294967000)
  %11 = call float @dx.op.binary.f32(i32 35, float %8, float 0)
  %12 = call float @dx.op.binary.f32(i32 36, float %11, float 4294967000)
  %13 = fptoui float %10 to i32
  %14 = fptoui float %12 to i32
  %15 = fcmp oge float %7, 4294967300
  %16 = fcmp oge float %8, 4294967300
  %17 = select i1 %15, i32 -1, i32 %13
  %18 = select i1 %16, i32 -1, i32 %14
  %19 = udiv i32 %17, 4
  %20 = udiv i32 %18, 4
  %21 = urem i32 %19, 2
  %22 = uitofp i32 %21 to float
  %23 = urem i32 %20, 2
  %24 = uitofp i32 %23 to float
  %25 = add i32 %19, %20
  %26 = urem i32 %25, 2
  %27 = uitofp i32 %26 to float
  %28 = fsub float 1, %22
  %29 = fsub float 1, %24
  %30 = fsub float 1, %27
  %31 = fsub float 1, 1
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %28)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %29)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %30)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %31)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare float @dx.op.binary.f32(i32, float, float) #0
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
!24 = void ()* @fs_keep
!25 = !"fs_keep"
!26 = !{!24, !25, !23, null, null}
; entry fs_add (fragment)
define void @fs_add() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = fcmp oeq float %0, %0
  %6 = fcmp oeq float %1, %1
  %7 = select i1 %5, float %0, float 0
  %8 = select i1 %6, float %1, float 0
  %9 = call float @dx.op.binary.f32(i32 35, float %7, float 0)
  %10 = call float @dx.op.binary.f32(i32 36, float %9, float 4294967000)
  %11 = call float @dx.op.binary.f32(i32 35, float %8, float 0)
  %12 = call float @dx.op.binary.f32(i32 36, float %11, float 4294967000)
  %13 = fptoui float %10 to i32
  %14 = fptoui float %12 to i32
  %15 = fcmp oge float %7, 4294967300
  %16 = fcmp oge float %8, 4294967300
  %17 = select i1 %15, i32 -1, i32 %13
  %18 = select i1 %16, i32 -1, i32 %14
  %19 = udiv i32 %17, 4
  %20 = udiv i32 %18, 4
  %21 = urem i32 %19, 2
  %22 = uitofp i32 %21 to float
  %23 = urem i32 %20, 2
  %24 = uitofp i32 %23 to float
  %25 = add i32 %19, %20
  %26 = urem i32 %25, 2
  %27 = uitofp i32 %26 to float
  %28 = fmul float 0.8, %22
  %29 = fmul float 0.2, %24
  %30 = fmul float 0.6, %27
  %31 = fmul float 1, 1
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %28)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %29)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %30)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %31)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare float @dx.op.binary.f32(i32, float, float) #0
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
!24 = void ()* @fs_add
!25 = !"fs_add"
!26 = !{!24, !25, !23, null, null}
=== shader acid_grid_array ===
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
  %5 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %6 = extractvalue %dx.types.CBufRet.i32 %2, 1
  %7 = add i32 %5, %6
  %8 = urem i32 %7, 4
  %9 = uitofp i32 %8 to float
  %10 = fmul float 0.5, %9
  %11 = fadd float -1, %10
  %12 = udiv i32 %7, 4
  %13 = uitofp i32 %12 to float
  %14 = fmul float 0.5, %13
  %15 = fadd float -1, %14
  %16 = fadd float %11, 0.5
  %17 = icmp eq i32 %4, 1
  %18 = xor i1 %17, true
  br i1 %18, label bb1, label bb2
bb1:
  %19 = icmp eq i32 %4, 2
  br label bb2
bb2:
  %20 = phi i1 [ %17, bb0 ], [ %19, bb1 ]
  %21 = xor i1 %20, true
  br i1 %21, label bb3, label bb4
bb3:
  %22 = icmp eq i32 %4, 4
  br label bb4
bb4:
  %23 = phi i1 [ %20, bb2 ], [ %22, bb3 ]
  %24 = select i1 %23, float %16, float %11
  %25 = fadd float %15, 0.5
  %26 = icmp eq i32 %4, 2
  %27 = xor i1 %26, true
  br i1 %27, label bb5, label bb6
bb5:
  %28 = icmp eq i32 %4, 4
  br label bb6
bb6:
  %29 = phi i1 [ %26, bb4 ], [ %28, bb5 ]
  %30 = xor i1 %29, true
  br i1 %30, label bb7, label bb8
bb7:
  %31 = icmp eq i32 %4, 5
  br label bb8
bb8:
  %32 = phi i1 [ %29, bb6 ], [ %31, bb7 ]
  %33 = select i1 %32, float %25, float %15
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %24)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %33)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.i32(i32 5, i32 1, i32 0, i8 0, i32 %7)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2
declare void @dx.op.storeOutput.i32(i32, i32, i32, i8, i32) #2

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
!35 = !{!0, !34, !18, !21, !20, !19, !0, !19, !0, !21, !16}
!36 = !{!33, !35}
!37 = !{!26, !36, null}
!38 = void ()* @vs
!39 = !{!38, !5, !37, !14, null}
; entry fs (fragment)
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }

define void @fs() {
bb0:
  %0 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call i32 @dx.op.binary.i32(i32 40, i32 %0, i32 15)
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 %1, i1 true)
  %3 = call %dx.types.ResRet.f32 @dx.op.textureLoad.f32(i32 66, %dx.types.Handle %2, i32 0, i32 0, i32 0, i32 undef, i32 undef, i32 undef, i32 undef)
  %4 = extractvalue %dx.types.ResRet.f32 %3, 0
  %5 = extractvalue %dx.types.ResRet.f32 %3, 1
  %6 = extractvalue %dx.types.ResRet.f32 %3, 2
  %7 = extractvalue %dx.types.ResRet.f32 %3, 3
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %4)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %7)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare %dx.types.ResRet.f32 @dx.op.textureLoad.f32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!17}
!dx.entryPoints = !{!38}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = [16 x %"class.Texture2D<vector<float, 4> >"]* undef
!10 = !"t"
!11 = i32 16
!12 = i32 9
!13 = !{!1, !12}
!14 = i32 2
!15 = !{!1, !9, !10, !1, !1, !11, !14, !1, !13}
!16 = !{!15}
!17 = !{!16, null, null, null}
!18 = i32 3
!19 = !{!18, !0}
!20 = !"LOC"
!21 = i8 5
!22 = i8 0
!23 = !{!1}
!24 = i8 1
!25 = !{!1, !20, !21, !22, !23, !24, !0, !24, !0, !22, !19}
!26 = !{!25}
!27 = i32 15
!28 = !{!18, !27}
!29 = !"SV_Target"
!30 = i8 9
!31 = i8 16
!32 = i8 4
!33 = !{!1, !29, !30, !31, !23, !22, !0, !32, !1, !22, !28}
!34 = !{!33}
!35 = !{!26, !34, null}
!36 = void ()* @fs
!37 = !"fs"
!38 = !{!36, !37, !35, !17, null}
=== shader acid_grid_single ===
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
  %5 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %6 = extractvalue %dx.types.CBufRet.i32 %2, 1
  %7 = add i32 %5, %6
  %8 = urem i32 %7, 4
  %9 = uitofp i32 %8 to float
  %10 = fmul float 0.5, %9
  %11 = fadd float -1, %10
  %12 = udiv i32 %7, 4
  %13 = uitofp i32 %12 to float
  %14 = fmul float 0.5, %13
  %15 = fadd float -1, %14
  %16 = fadd float %11, 0.5
  %17 = icmp eq i32 %4, 1
  %18 = xor i1 %17, true
  br i1 %18, label bb1, label bb2
bb1:
  %19 = icmp eq i32 %4, 2
  br label bb2
bb2:
  %20 = phi i1 [ %17, bb0 ], [ %19, bb1 ]
  %21 = xor i1 %20, true
  br i1 %21, label bb3, label bb4
bb3:
  %22 = icmp eq i32 %4, 4
  br label bb4
bb4:
  %23 = phi i1 [ %20, bb2 ], [ %22, bb3 ]
  %24 = select i1 %23, float %16, float %11
  %25 = fadd float %15, 0.5
  %26 = icmp eq i32 %4, 2
  %27 = xor i1 %26, true
  br i1 %27, label bb5, label bb6
bb5:
  %28 = icmp eq i32 %4, 4
  br label bb6
bb6:
  %29 = phi i1 [ %26, bb4 ], [ %28, bb5 ]
  %30 = xor i1 %29, true
  br i1 %30, label bb7, label bb8
bb7:
  %31 = icmp eq i32 %4, 5
  br label bb8
bb8:
  %32 = phi i1 [ %29, bb6 ], [ %31, bb7 ]
  %33 = select i1 %32, float %25, float %15
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %24)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %33)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.i32(i32 5, i32 1, i32 0, i8 0, i32 %7)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2
declare void @dx.op.storeOutput.i32(i32, i32, i32, i8, i32) #2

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
!35 = !{!0, !34, !18, !21, !20, !19, !0, !19, !0, !21, !16}
!36 = !{!33, !35}
!37 = !{!26, !36, null}
!38 = void ()* @vs
!39 = !{!38, !5, !37, !14, null}
; entry fs (fragment)
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }

define void @fs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 0, i1 false)
  %1 = call %dx.types.ResRet.f32 @dx.op.textureLoad.f32(i32 66, %dx.types.Handle %0, i32 0, i32 0, i32 0, i32 undef, i32 undef, i32 undef, i32 undef)
  %2 = extractvalue %dx.types.ResRet.f32 %1, 0
  %3 = extractvalue %dx.types.ResRet.f32 %1, 1
  %4 = extractvalue %dx.types.ResRet.f32 %1, 2
  %5 = extractvalue %dx.types.ResRet.f32 %1, 3
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %2)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %3)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %4)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %5)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare %dx.types.ResRet.f32 @dx.op.textureLoad.f32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!16}
!dx.entryPoints = !{!31}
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
!20 = !"SV_Target"
!21 = i8 9
!22 = i8 16
!23 = !{!1}
!24 = i8 0
!25 = i8 4
!26 = !{!1, !20, !21, !22, !23, !24, !0, !25, !1, !24, !19}
!27 = !{!26}
!28 = !{null, !27, null}
!29 = void ()* @fs
!30 = !"fs"
!31 = !{!29, !30, !28, !16, null}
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
=== shader occlusion_depth ===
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
  %5 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %6 = extractvalue %dx.types.CBufRet.i32 %2, 1
  %7 = add i32 %5, %6
  %8 = shl i32 %4, 1
  %9 = and i32 %8, 2
  %10 = uitofp i32 %9 to float
  %11 = and i32 %4, 2
  %12 = uitofp i32 %11 to float
  %13 = fmul float %10, 2
  %14 = fmul float %12, 2
  %15 = fsub float %13, 1
  %16 = fsub float %14, 1
  %17 = uitofp i32 %7 to float
  %18 = fmul float %17, 0.25
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %16)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %18)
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
=== shader acid_discard ===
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
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = fcmp oeq float %0, %0
  %6 = fcmp oeq float %1, %1
  %7 = select i1 %5, float %0, float 0
  %8 = select i1 %6, float %1, float 0
  %9 = call float @dx.op.binary.f32(i32 35, float %7, float 0)
  %10 = call float @dx.op.binary.f32(i32 36, float %9, float 4294967000)
  %11 = call float @dx.op.binary.f32(i32 35, float %8, float 0)
  %12 = call float @dx.op.binary.f32(i32 36, float %11, float 4294967000)
  %13 = fptoui float %10 to i32
  %14 = fptoui float %12 to i32
  %15 = fcmp oge float %7, 4294967300
  %16 = fcmp oge float %8, 4294967300
  %17 = select i1 %15, i32 -1, i32 %13
  %18 = select i1 %16, i32 -1, i32 %14
  %19 = and i32 %17, 1
  %20 = icmp eq i32 %19, 1
  br i1 %20, label bb1, label bb2
bb1:
  %21 = and i32 %18, 1
  %22 = icmp eq i32 %21, 1
  br label bb2
bb2:
  %23 = phi i1 [ %20, bb0 ], [ %22, bb1 ]
  br i1 %23, label bb3, label bb4
bb3:
  call void @dx.op.discard(i32 82, i1 true)
  br label bb4
bb4:
  %24 = fmul float %0, %0
  %25 = fdiv float %24, 128
  %26 = fmul float %1, %1
  %27 = fdiv float %26, 256
  %28 = fadd float %25, %27
  %29 = call float @dx.op.unary.f32(i32 83, float %28)
  %30 = call float @dx.op.unary.f32(i32 6, float %29)
  %31 = call float @dx.op.unary.f32(i32 84, float %28)
  %32 = call float @dx.op.unary.f32(i32 6, float %31)
  %33 = fadd float %30, %32
  %34 = call float @dx.op.unary.f32(i32 22, float %28)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %33)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %34)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0.25)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare float @dx.op.binary.f32(i32, float, float) #0
declare void @dx.op.discard(i32, i1) #1
declare float @dx.op.unary.f32(i32, float) #0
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
!24 = void ()* @fs
!25 = !"fs"
!26 = !{!24, !25, !23, null, null}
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
=== shader discard_atomics ===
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
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }

define void @fs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %5 = fdiv float 1, %4
  %6 = fcmp oeq float %1, %1
  %7 = select i1 %6, float %1, float 0
  %8 = call float @dx.op.binary.f32(i32 35, float %7, float 0)
  %9 = call float @dx.op.binary.f32(i32 36, float %8, float 4294967000)
  %10 = fptoui float %9 to i32
  %11 = fcmp oge float %7, 4294967300
  %12 = select i1 %11, i32 -1, i32 %10
  %13 = and i32 %12, 1
  %14 = icmp eq i32 %13, 1
  br i1 %14, label bb1, label bb2
bb1:
  call void @dx.op.discard(i32 82, i1 true)
  br label bb2
bb2:
  %15 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 0, i32 0, i32 undef, i32 undef, i32 1)
  %16 = and i32 %12, 1
  %17 = and i32 %16, 31
  %18 = shl i32 1, %17
  %19 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 2, i32 4, i32 undef, i32 undef, i32 %18)
  %20 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 8, i32 8, i32 undef, i32 undef, i32 9)
  %21 = add i32 %15, 1
  %22 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 7, i32 12, i32 undef, i32 undef, i32 %21)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #1
declare float @dx.op.binary.f32(i32, float, float) #1
declare void @dx.op.discard(i32, i1) #2
declare i32 @dx.op.atomicBinOp.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32) #2
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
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
!9 = %struct.RWByteAddressBuffer* undef
!10 = !"r"
!11 = i32 11
!12 = !{!1, !9, !10, !1, !1, !0, !11, !8, !8, !8, null}
!13 = !{!12}
!14 = !{null, !13, null, null}
!15 = i32 3
!16 = i32 15
!17 = !{!15, !16}
!18 = !"SV_Position"
!19 = i8 9
!20 = i8 3
!21 = !{!1}
!22 = i8 4
!23 = i8 0
!24 = !{!1, !18, !19, !20, !21, !22, !0, !22, !1, !23, !17}
!25 = !{!24}
!26 = !"SV_Target"
!27 = i8 16
!28 = !{!1, !26, !19, !27, !21, !23, !0, !22, !1, !23, !17}
!29 = !{!28}
!30 = !{!25, !29, null}
!31 = i64 16
!32 = !{!1, !31}
!33 = void ()* @fs
!34 = !"fs"
!35 = !{!33, !34, !30, !14, !32}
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
=== shader workgroup_reduce ===
; entry main (compute)
%struct.ByteAddressBuffer = type { i32 }
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.i32 = type { i32, i32, i32, i32, i32 }

@partial = external addrspace(3) global [64 x i32], align 4
@total = external addrspace(3) global i32, align 4

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 1, i1 false)
  %2 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %3 = call i32 @dx.op.groupId.i32(i32 94, i32 0)
  %4 = call i32 @dx.op.groupId.i32(i32 94, i32 1)
  %5 = call i32 @dx.op.groupId.i32(i32 94, i32 2)
  %6 = icmp eq i32 %2, 0
  br i1 %6, label bb1, label bb2
bb1:
  store i32 0, i32 addrspace(3)* @total, align 4
  br label bb2
bb2:
  %7 = icmp ult i32 %2, 64
  br i1 %7, label bb3, label bb4
bb3:
  %8 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 63)
  %9 = getelementptr [64 x i32], [64 x i32] addrspace(3)* @partial, i32 0, i32 %8
  store i32 0, i32 addrspace(3)* %9, align 4
  br label bb4
bb4:
  call void @dx.op.barrier(i32 80, i32 9)
  %10 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 63)
  %11 = mul i32 %3, 64
  %12 = add i32 %11, %2
  %13 = mul i32 %12, 4
  %14 = call %dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32 68, %dx.types.Handle %0, i32 %13, i32 undef)
  %15 = extractvalue %dx.types.ResRet.i32 %14, 0
  %16 = getelementptr [64 x i32], [64 x i32] addrspace(3)* @partial, i32 0, i32 %10
  store i32 %15, i32 addrspace(3)* %16, align 4
  br label bb5
bb5:
  %17 = phi i32 [ 32, bb4 ], [ %30, bb10 ]
  %18 = icmp ugt i32 %17, 0
  %19 = xor i1 %18, true
  br i1 %19, label bb6, label bb7
bb6:
  br label bb11
bb7:
  call void @dx.op.barrier(i32 80, i32 9)
  %20 = icmp ult i32 %2, %17
  br i1 %20, label bb8, label bb9
bb8:
  %21 = call i32 @dx.op.binary.i32(i32 40, i32 %2, i32 63)
  %22 = getelementptr [64 x i32], [64 x i32] addrspace(3)* @partial, i32 0, i32 %21
  %23 = load i32, i32 addrspace(3)* %22, align 4
  %24 = add i32 %2, %17
  %25 = call i32 @dx.op.binary.i32(i32 40, i32 %24, i32 63)
  %26 = getelementptr [64 x i32], [64 x i32] addrspace(3)* @partial, i32 0, i32 %25
  %27 = load i32, i32 addrspace(3)* %26, align 4
  %28 = add i32 %23, %27
  %29 = getelementptr [64 x i32], [64 x i32] addrspace(3)* @partial, i32 0, i32 %21
  store i32 %28, i32 addrspace(3)* %29, align 4
  br label bb9
bb9:
  br label bb10
bb10:
  %30 = udiv i32 %17, 2
  br label bb5
bb11:
  %31 = icmp eq i32 %2, 0
  br i1 %31, label bb12, label bb13
bb12:
  %32 = getelementptr [64 x i32], [64 x i32] addrspace(3)* @partial, i32 0, i32 0
  %33 = load i32, i32 addrspace(3)* %32, align 4
  store i32 %33, i32 addrspace(3)* @total, align 4
  br label bb13
bb13:
  call void @dx.op.barrier(i32 80, i32 9)
  %34 = load i32, i32 addrspace(3)* @total, align 4
  call void @dx.op.barrier(i32 80, i32 9)
  %35 = mul i32 %3, 128
  %36 = add i32 %35, %2
  %37 = add i32 %34, %2
  %38 = mul i32 %36, 4
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %1, i32 %38, i32 undef, i32 %37, i32 undef, i32 undef, i32 undef, i8 1)
  call void @dx.op.barrier(i32 80, i32 3)
  call void @dx.op.barrier(i32 80, i32 3)
  %39 = icmp ugt i32 %34, 0
  br i1 %39, label bb14, label bb15
bb14:
  %40 = add i32 %35, 64
  %41 = add i32 %40, %2
  %42 = add i32 %35, 63
  %43 = sub i32 %42, %2
  %44 = mul i32 %43, 4
  %45 = call %dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32 68, %dx.types.Handle %1, i32 %44, i32 undef)
  %46 = extractvalue %dx.types.ResRet.i32 %45, 0
  %47 = add i32 %46, 1
  %48 = mul i32 %41, 4
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %1, i32 %48, i32 undef, i32 %47, i32 undef, i32 undef, i32 undef, i8 1)
  br label bb15
bb15:
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare i32 @dx.op.groupId.i32(i32, i32) #1
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.barrier(i32, i32) #2
declare %dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32, %dx.types.Handle, i32, i32) #0
declare void @dx.op.bufferStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i8) #3

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { noduplicate nounwind }
attributes #3 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!18}
!dx.entryPoints = !{!26}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %struct.ByteAddressBuffer* undef
!10 = !"src"
!11 = i32 11
!12 = !{!1, !9, !10, !1, !1, !0, !11, !1, null}
!13 = %struct.RWByteAddressBuffer* undef
!14 = !"out"
!15 = !{!1, !13, !14, !1, !0, !0, !11, !8, !8, !8, null}
!16 = !{!12}
!17 = !{!15}
!18 = !{!16, !17, null, null}
!19 = i64 16
!20 = i32 4
!21 = i32 64
!22 = !{!21, !0, !0}
!23 = !{!1, !19, !20, !22}
!24 = void ()* @main
!25 = !"main"
!26 = !{!24, !25, null, !18, !23}
=== shader workgroup_zero ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }

@w.0 = external addrspace(3) global [120 x i32], align 4
@w.1 = external addrspace(3) global [80 x i32], align 4
@one = external addrspace(3) global i32, align 4

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %2 = call i32 @dx.op.groupId.i32(i32 94, i32 0)
  %3 = call i32 @dx.op.groupId.i32(i32 94, i32 1)
  %4 = call i32 @dx.op.groupId.i32(i32 94, i32 2)
  %5 = icmp eq i32 %1, 0
  br i1 %5, label bb1, label bb2
bb1:
  store i32 0, i32 addrspace(3)* @one, align 4
  br label bb2
bb2:
  br label bb3
bb3:
  %6 = phi i32 [ %1, bb2 ], [ %15, bb6 ]
  %7 = icmp uge i32 %6, 120
  br i1 %7, label bb4, label bb5
bb4:
  br label bb7
bb5:
  %8 = udiv i32 %6, 3
  %9 = call i32 @dx.op.binary.i32(i32 40, i32 %8, i32 39)
  %10 = urem i32 %6, 3
  %11 = call i32 @dx.op.binary.i32(i32 40, i32 %10, i32 2)
  %12 = mul i32 %9, 3
  %13 = add i32 %12, %11
  %14 = getelementptr [120 x i32], [120 x i32] addrspace(3)* @w.0, i32 0, i32 %13
  store i32 0, i32 addrspace(3)* %14, align 4
  br label bb6
bb6:
  %15 = add i32 %6, 16
  br label bb3
bb7:
  br label bb8
bb8:
  %16 = phi i32 [ %1, bb7 ], [ %24, bb11 ]
  %17 = icmp uge i32 %16, 40
  br i1 %17, label bb9, label bb10
bb9:
  br label bb12
bb10:
  %18 = call i32 @dx.op.binary.i32(i32 40, i32 %16, i32 39)
  %19 = mul i32 %18, 2
  %20 = getelementptr [80 x i32], [80 x i32] addrspace(3)* @w.1, i32 0, i32 %19
  store i32 0, i32 addrspace(3)* %20, align 4
  %21 = mul i32 %18, 2
  %22 = add i32 %21, 1
  %23 = getelementptr [80 x i32], [80 x i32] addrspace(3)* @w.1, i32 0, i32 %22
  store i32 0, i32 addrspace(3)* %23, align 4
  br label bb11
bb11:
  %24 = add i32 %16, 16
  br label bb8
bb12:
  call void @dx.op.barrier(i32 80, i32 9)
  br label bb13
bb13:
  %25 = phi i32 [ %1, bb12 ], [ %57, bb16 ]
  %26 = phi i32 [ 0, bb12 ], [ %56, bb16 ]
  %27 = icmp ult i32 %25, 40
  %28 = xor i1 %27, true
  br i1 %28, label bb14, label bb15
bb14:
  br label bb17
bb15:
  %29 = call i32 @dx.op.binary.i32(i32 40, i32 %25, i32 39)
  %30 = mul i32 %29, 3
  %31 = getelementptr [120 x i32], [120 x i32] addrspace(3)* @w.0, i32 0, i32 %30
  %32 = load i32, i32 addrspace(3)* %31, align 4
  %33 = call i32 @dx.op.binary.i32(i32 40, i32 %25, i32 39)
  %34 = mul i32 %33, 3
  %35 = add i32 %34, 1
  %36 = getelementptr [120 x i32], [120 x i32] addrspace(3)* @w.0, i32 0, i32 %35
  %37 = load i32, i32 addrspace(3)* %36, align 4
  %38 = add i32 %32, %37
  %39 = call i32 @dx.op.binary.i32(i32 40, i32 %25, i32 39)
  %40 = mul i32 %39, 3
  %41 = add i32 %40, 2
  %42 = getelementptr [120 x i32], [120 x i32] addrspace(3)* @w.0, i32 0, i32 %41
  %43 = load i32, i32 addrspace(3)* %42, align 4
  %44 = add i32 %38, %43
  %45 = call i32 @dx.op.binary.i32(i32 40, i32 %25, i32 39)
  %46 = mul i32 %45, 2
  %47 = getelementptr [80 x i32], [80 x i32] addrspace(3)* @w.1, i32 0, i32 %46
  %48 = load i32, i32 addrspace(3)* %47, align 4
  %49 = add i32 %44, %48
  %50 = call i32 @dx.op.binary.i32(i32 40, i32 %25, i32 39)
  %51 = mul i32 %50, 2
  %52 = add i32 %51, 1
  %53 = getelementptr [80 x i32], [80 x i32] addrspace(3)* @w.1, i32 0, i32 %52
  %54 = load i32, i32 addrspace(3)* %53, align 4
  %55 = add i32 %49, %54
  %56 = add i32 %26, %55
  br label bb16
bb16:
  %57 = add i32 %25, 16
  br label bb13
bb17:
  %58 = icmp eq i32 %1, 0
  br i1 %58, label bb18, label bb19
bb18:
  %59 = load i32, i32 addrspace(3)* @one, align 4
  %60 = add i32 %26, %59
  store i32 11, i32 addrspace(3)* @one, align 4
  br label bb19
bb19:
  %61 = phi i32 [ %26, bb17 ], [ %60, bb18 ]
  %62 = mul i32 %2, 16
  %63 = add i32 %62, %1
  %64 = mul i32 %63, 4
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 %64, i32 undef, i32 %61, i32 undef, i32 undef, i32 undef, i8 1)
  br label bb20
bb20:
  %65 = phi i32 [ %1, bb19 ], [ %83, bb23 ]
  %66 = icmp ult i32 %65, 40
  %67 = xor i1 %66, true
  br i1 %67, label bb21, label bb22
bb21:
  br label bb24
bb22:
  %68 = call i32 @dx.op.binary.i32(i32 40, i32 %65, i32 39)
  %69 = add i32 %65, 1
  %70 = mul i32 %68, 3
  %71 = getelementptr [120 x i32], [120 x i32] addrspace(3)* @w.0, i32 0, i32 %70
  store i32 %69, i32 addrspace(3)* %71, align 4
  %72 = mul i32 %68, 3
  %73 = add i32 %72, 1
  %74 = getelementptr [120 x i32], [120 x i32] addrspace(3)* @w.0, i32 0, i32 %73
  store i32 7, i32 addrspace(3)* %74, align 4
  %75 = mul i32 %68, 3
  %76 = add i32 %75, 2
  %77 = getelementptr [120 x i32], [120 x i32] addrspace(3)* @w.0, i32 0, i32 %76
  store i32 9, i32 addrspace(3)* %77, align 4
  %78 = mul i32 %68, 2
  %79 = getelementptr [80 x i32], [80 x i32] addrspace(3)* @w.1, i32 0, i32 %78
  store i32 3, i32 addrspace(3)* %79, align 4
  %80 = mul i32 %68, 2
  %81 = add i32 %80, 1
  %82 = getelementptr [80 x i32], [80 x i32] addrspace(3)* @w.1, i32 0, i32 %81
  store i32 5, i32 addrspace(3)* %82, align 4
  br label bb23
bb23:
  %83 = add i32 %65, 16
  br label bb20
bb24:
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare i32 @dx.op.groupId.i32(i32, i32) #1
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.barrier(i32, i32) #2
declare void @dx.op.bufferStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i8) #3

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { noduplicate nounwind }
attributes #3 = { nounwind }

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
!10 = !"out"
!11 = i32 11
!12 = !{!1, !9, !10, !1, !1, !0, !11, !8, !8, !8, null}
!13 = !{!12}
!14 = !{null, !13, null, null}
!15 = i64 16
!16 = i32 4
!17 = i32 16
!18 = !{!17, !0, !0}
!19 = !{!1, !15, !16, !18}
!20 = void ()* @main
!21 = !"main"
!22 = !{!20, !21, null, !14, !19}
=== shader uniform_narrow_matrices ===
; entry main (compute)
%cbuffer.u = type { [8 x <4 x i32>] }
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.f32 = type { float, float, float, float }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 1, i1 false)
  %2 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %3 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)
  %4 = extractvalue %dx.types.CBufRet.f32 %3, 0
  %5 = extractvalue %dx.types.CBufRet.f32 %3, 1
  %6 = extractvalue %dx.types.CBufRet.f32 %3, 2
  %7 = extractvalue %dx.types.CBufRet.f32 %3, 3
  %8 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 1)
  %9 = extractvalue %dx.types.CBufRet.f32 %8, 0
  %10 = extractvalue %dx.types.CBufRet.f32 %8, 1
  %11 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 2)
  %12 = extractvalue %dx.types.CBufRet.f32 %11, 0
  %13 = extractvalue %dx.types.CBufRet.f32 %11, 1
  %14 = extractvalue %dx.types.CBufRet.f32 %11, 2
  %15 = extractvalue %dx.types.CBufRet.f32 %11, 3
  %16 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 3)
  %17 = extractvalue %dx.types.CBufRet.f32 %16, 0
  %18 = extractvalue %dx.types.CBufRet.f32 %16, 1
  %19 = extractvalue %dx.types.CBufRet.f32 %16, 2
  %20 = extractvalue %dx.types.CBufRet.f32 %16, 3
  %21 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 4)
  %22 = extractvalue %dx.types.CBufRet.f32 %21, 0
  %23 = extractvalue %dx.types.CBufRet.f32 %21, 1
  %24 = extractvalue %dx.types.CBufRet.f32 %21, 2
  %25 = extractvalue %dx.types.CBufRet.f32 %21, 3
  %26 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 5)
  %27 = extractvalue %dx.types.CBufRet.f32 %26, 0
  %28 = extractvalue %dx.types.CBufRet.f32 %26, 1
  %29 = extractvalue %dx.types.CBufRet.f32 %26, 2
  %30 = extractvalue %dx.types.CBufRet.f32 %26, 3
  %31 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 6)
  %32 = extractvalue %dx.types.CBufRet.f32 %31, 0
  %33 = extractvalue %dx.types.CBufRet.f32 %31, 1
  %34 = extractvalue %dx.types.CBufRet.f32 %31, 2
  %35 = extractvalue %dx.types.CBufRet.f32 %31, 3
  %36 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 7)
  %37 = extractvalue %dx.types.CBufRet.f32 %36, 0
  %38 = extractvalue %dx.types.CBufRet.f32 %36, 1
  %39 = extractvalue %dx.types.CBufRet.f32 %36, 2
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %1, i32 0, i32 undef, float %4, float undef, float undef, float undef, i8 1)
  %40 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)
  %41 = extractvalue %dx.types.CBufRet.f32 %40, 1
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %1, i32 4, i32 undef, float %41, float undef, float undef, float undef, i8 1)
  %42 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)
  %43 = extractvalue %dx.types.CBufRet.f32 %42, 2
  %44 = extractvalue %dx.types.CBufRet.f32 %42, 3
  %45 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 1)
  %46 = extractvalue %dx.types.CBufRet.f32 %45, 0
  %47 = extractvalue %dx.types.CBufRet.f32 %45, 1
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %1, i32 8, i32 undef, float %43, float undef, float undef, float undef, i8 1)
  %48 = add i32 1, %2
  %49 = call i32 @dx.op.binary.i32(i32 40, i32 %48, i32 1)
  %50 = icmp eq i32 %49, 0
  %51 = select i1 %50, float %43, float %44
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %1, i32 12, i32 undef, float %51, float undef, float undef, float undef, i8 1)
  %52 = add i32 1, %2
  %53 = mul i32 %52, 8
  %54 = add i32 %53, 8
  %55 = lshr i32 %54, 4
  %56 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 %55)
  %57 = extractvalue %dx.types.CBufRet.f32 %56, 0
  %58 = extractvalue %dx.types.CBufRet.f32 %56, 1
  %59 = extractvalue %dx.types.CBufRet.f32 %56, 2
  %60 = extractvalue %dx.types.CBufRet.f32 %56, 3
  %61 = lshr i32 %54, 2
  %62 = and i32 %61, 3
  %63 = icmp eq i32 %62, 2
  %64 = select i1 %63, float %59, float %60
  %65 = icmp eq i32 %62, 1
  %66 = select i1 %65, float %58, float %64
  %67 = icmp eq i32 %62, 0
  %68 = select i1 %67, float %57, float %66
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %1, i32 16, i32 undef, float %68, float undef, float undef, float undef, i8 1)
  %69 = add i32 1, %2
  %70 = mul i32 %69, 4
  %71 = add i32 %70, 16
  %72 = lshr i32 %71, 4
  %73 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 %72)
  %74 = extractvalue %dx.types.CBufRet.f32 %73, 0
  %75 = extractvalue %dx.types.CBufRet.f32 %73, 1
  %76 = extractvalue %dx.types.CBufRet.f32 %73, 2
  %77 = extractvalue %dx.types.CBufRet.f32 %73, 3
  %78 = lshr i32 %71, 2
  %79 = and i32 %78, 3
  %80 = icmp eq i32 %79, 2
  %81 = select i1 %80, float %76, float %77
  %82 = icmp eq i32 %79, 1
  %83 = select i1 %82, float %75, float %81
  %84 = icmp eq i32 %79, 0
  %85 = select i1 %84, float %74, float %83
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %1, i32 20, i32 undef, float %85, float undef, float undef, float undef, i8 1)
  br label bb1
bb1:
  %86 = phi i32 [ 0, bb0 ], [ %141, bb9 ]
  %87 = icmp ult i32 %86, 2
  %88 = xor i1 %87, true
  br i1 %88, label bb2, label bb3
bb2:
  br label bb10
bb3:
  br label bb4
bb4:
  %89 = phi i32 [ 0, bb3 ], [ %140, bb7 ]
  %90 = icmp ult i32 %89, 4
  %91 = xor i1 %90, true
  br i1 %91, label bb5, label bb6
bb5:
  br label bb8
bb6:
  %92 = mul i32 %86, 8
  %93 = add i32 6, %92
  %94 = mul i32 %89, 2
  %95 = add i32 %93, %94
  %96 = mul i32 %86, 32
  %97 = mul i32 %89, 8
  %98 = add i32 %96, %97
  %99 = add i32 %98, 32
  %100 = lshr i32 %99, 4
  %101 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 %100)
  %102 = extractvalue %dx.types.CBufRet.f32 %101, 0
  %103 = extractvalue %dx.types.CBufRet.f32 %101, 1
  %104 = extractvalue %dx.types.CBufRet.f32 %101, 2
  %105 = extractvalue %dx.types.CBufRet.f32 %101, 3
  %106 = lshr i32 %99, 2
  %107 = and i32 %106, 3
  %108 = icmp eq i32 %107, 2
  %109 = select i1 %108, float %104, float %105
  %110 = icmp eq i32 %107, 1
  %111 = select i1 %110, float %103, float %109
  %112 = icmp eq i32 %107, 0
  %113 = select i1 %112, float %102, float %111
  %114 = mul i32 %95, 4
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %1, i32 %114, i32 undef, float %113, float undef, float undef, float undef, i8 1)
  %115 = mul i32 %86, 8
  %116 = add i32 7, %115
  %117 = mul i32 %89, 2
  %118 = add i32 %116, %117
  %119 = call i32 @dx.op.binary.i32(i32 40, i32 %86, i32 1)
  %120 = icmp eq i32 %119, 0
  %121 = select i1 %120, float %12, float %22
  %122 = select i1 %120, float %13, float %23
  %123 = select i1 %120, float %14, float %24
  %124 = select i1 %120, float %15, float %25
  %125 = select i1 %120, float %17, float %27
  %126 = select i1 %120, float %18, float %28
  %127 = select i1 %120, float %19, float %29
  %128 = select i1 %120, float %20, float %30
  %129 = call i32 @dx.op.binary.i32(i32 40, i32 %89, i32 3)
  %130 = icmp eq i32 %129, 2
  %131 = select i1 %130, float %125, float %127
  %132 = select i1 %130, float %126, float %128
  %133 = icmp eq i32 %129, 1
  %134 = select i1 %133, float %123, float %131
  %135 = select i1 %133, float %124, float %132
  %136 = icmp eq i32 %129, 0
  %137 = select i1 %136, float %121, float %134
  %138 = select i1 %136, float %122, float %135
  %139 = mul i32 %118, 4
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %1, i32 %139, i32 undef, float %138, float undef, float undef, float undef, i8 1)
  br label bb7
bb7:
  %140 = add i32 %89, 1
  br label bb4
bb8:
  br label bb9
bb9:
  %141 = add i32 %86, 1
  br label bb1
bb10:
  br label bb11
bb11:
  %142 = phi i32 [ 0, bb10 ], [ %182, bb14 ]
  %143 = icmp ult i32 %142, 3
  %144 = xor i1 %143, true
  br i1 %144, label bb12, label bb13
bb12:
  br label bb15
bb13:
  %145 = mul i32 %142, 8
  %146 = add i32 %145, 96
  %147 = lshr i32 %146, 4
  %148 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 %147)
  %149 = extractvalue %dx.types.CBufRet.f32 %148, 0
  %150 = extractvalue %dx.types.CBufRet.f32 %148, 1
  %151 = extractvalue %dx.types.CBufRet.f32 %148, 2
  %152 = extractvalue %dx.types.CBufRet.f32 %148, 3
  %153 = lshr i32 %146, 2
  %154 = and i32 %153, 3
  %155 = icmp eq i32 %154, 2
  %156 = select i1 %155, float %151, float %152
  %157 = icmp eq i32 %154, 1
  %158 = select i1 %157, float %150, float %156
  %159 = icmp eq i32 %154, 0
  %160 = select i1 %159, float %149, float %158
  %161 = add i32 %145, 100
  %162 = lshr i32 %161, 4
  %163 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 %162)
  %164 = extractvalue %dx.types.CBufRet.f32 %163, 0
  %165 = extractvalue %dx.types.CBufRet.f32 %163, 1
  %166 = extractvalue %dx.types.CBufRet.f32 %163, 2
  %167 = extractvalue %dx.types.CBufRet.f32 %163, 3
  %168 = lshr i32 %161, 2
  %169 = and i32 %168, 3
  %170 = icmp eq i32 %169, 2
  %171 = select i1 %170, float %166, float %167
  %172 = icmp eq i32 %169, 1
  %173 = select i1 %172, float %165, float %171
  %174 = icmp eq i32 %169, 0
  %175 = select i1 %174, float %164, float %173
  %176 = mul i32 %142, 2
  %177 = add i32 22, %176
  %178 = mul i32 %177, 4
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %1, i32 %178, i32 undef, float %160, float undef, float undef, float undef, i8 1)
  %179 = mul i32 %142, 2
  %180 = add i32 23, %179
  %181 = mul i32 %180, 4
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %1, i32 %181, i32 undef, float %175, float undef, float undef, float undef, i8 1)
  br label bb14
bb14:
  %182 = add i32 %142, 1
  br label bb11
bb15:
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %1, i32 112, i32 undef, float %39, float undef, float undef, float undef, i8 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32, %dx.types.Handle, i32) #0
declare void @dx.op.bufferStore.f32(i32, %dx.types.Handle, i32, i32, float, float, float, float, i8) #2
declare i32 @dx.op.binary.i32(i32, i32, i32) #1

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!19}
!dx.entryPoints = !{!26}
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
!11 = i32 128
!12 = !{!1, !9, !10, !1, !1, !0, !11, null}
!13 = %struct.RWByteAddressBuffer* undef
!14 = !"out"
!15 = i32 11
!16 = !{!1, !13, !14, !1, !0, !0, !15, !8, !8, !8, null}
!17 = !{!16}
!18 = !{!12}
!19 = !{null, !17, !18, null}
!20 = i64 16
!21 = i32 4
!22 = !{!0, !0, !0}
!23 = !{!1, !20, !21, !22}
!24 = void ()* @main
!25 = !"main"
!26 = !{!24, !25, null, !19, !23}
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
=== shader storage_rgba8unorm_rw ===
; entry main (compute)
%"class.RWTexture2D<vector<float, 4> >" = type { <4 x float> }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.threadId.i32(i32 93, i32 0)
  %2 = call i32 @dx.op.threadId.i32(i32 93, i32 1)
  %3 = call i32 @dx.op.threadId.i32(i32 93, i32 2)
  %4 = call %dx.types.ResRet.f32 @dx.op.textureLoad.f32(i32 66, %dx.types.Handle %0, i32 undef, i32 %1, i32 %2, i32 undef, i32 undef, i32 undef, i32 undef)
  %5 = extractvalue %dx.types.ResRet.f32 %4, 0
  %6 = extractvalue %dx.types.ResRet.f32 %4, 1
  %7 = extractvalue %dx.types.ResRet.f32 %4, 2
  %8 = extractvalue %dx.types.ResRet.f32 %4, 3
  %9 = uitofp i32 %1 to float
  %10 = uitofp i32 %2 to float
  %11 = fdiv float %9, 255
  %12 = fdiv float %10, 255
  %13 = fdiv float 1, 255
  %14 = fdiv float 1, 255
  %15 = fadd float %5, %11
  %16 = fadd float %6, %12
  %17 = fadd float %7, %13
  %18 = fadd float %8, %14
  call void @dx.op.textureStore.f32(i32 67, %dx.types.Handle %0, i32 %1, i32 %2, i32 undef, float %15, float %16, float %17, float %18, i8 15)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.threadId.i32(i32, i32) #1
declare %dx.types.ResRet.f32 @dx.op.textureLoad.f32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i32) #0
declare void @dx.op.textureStore.f32(i32, %dx.types.Handle, i32, i32, i32, float, float, float, float, i8) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!16}
!dx.entryPoints = !{!23}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %"class.RWTexture2D<vector<float, 4> >"* undef
!10 = !"t"
!11 = i32 9
!12 = !{!1, !11}
!13 = i32 2
!14 = !{!1, !9, !10, !1, !1, !0, !13, !8, !8, !8, !12}
!15 = !{!14}
!16 = !{null, !15, null, null}
!17 = i64 8192
!18 = i32 4
!19 = !{!18, !18, !0}
!20 = !{!1, !17, !18, !19}
!21 = void ()* @main
!22 = !"main"
!23 = !{!21, !22, null, !16, !20}
=== shader storage_bgra8unorm ===
; entry main (compute)
%"class.RWTexture2D<vector<float, 4> >" = type { <4 x float> }
%dx.types.Handle = type { i8* }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.threadId.i32(i32 93, i32 0)
  %2 = call i32 @dx.op.threadId.i32(i32 93, i32 1)
  %3 = call i32 @dx.op.threadId.i32(i32 93, i32 2)
  %4 = uitofp i32 %1 to float
  %5 = uitofp i32 %2 to float
  %6 = fdiv float %4, 255
  %7 = fdiv float %5, 255
  %8 = fdiv float 7, 255
  %9 = fdiv float 255, 255
  call void @dx.op.textureStore.f32(i32 67, %dx.types.Handle %0, i32 %1, i32 %2, i32 undef, float %6, float %7, float %8, float %9, i8 15)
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
!9 = %"class.RWTexture2D<vector<float, 4> >"* undef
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
=== shader sample_row ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%struct.SamplerState = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 3, i32 0, i32 1, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 0, i1 false)
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 2, i1 false)
  %3 = call %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32 62, %dx.types.Handle %1, %dx.types.Handle %0, float 0.25, float 0.5, float undef, float undef, i32 0, i32 0, i32 undef, float 0)
  %4 = extractvalue %dx.types.ResRet.f32 %3, 0
  %5 = extractvalue %dx.types.ResRet.f32 %3, 1
  %6 = extractvalue %dx.types.ResRet.f32 %3, 2
  %7 = extractvalue %dx.types.ResRet.f32 %3, 3
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %2, i32 0, i32 undef, float %4, float undef, float undef, float undef, i8 1)
  %8 = call %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32 62, %dx.types.Handle %1, %dx.types.Handle %0, float 0.375, float 0.5, float undef, float undef, i32 0, i32 0, i32 undef, float 0)
  %9 = extractvalue %dx.types.ResRet.f32 %8, 0
  %10 = extractvalue %dx.types.ResRet.f32 %8, 1
  %11 = extractvalue %dx.types.ResRet.f32 %8, 2
  %12 = extractvalue %dx.types.ResRet.f32 %8, 3
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %2, i32 4, i32 undef, float %9, float undef, float undef, float undef, i8 1)
  %13 = call %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32 62, %dx.types.Handle %1, %dx.types.Handle %0, float 0.5, float 0.5, float undef, float undef, i32 0, i32 0, i32 undef, float 0)
  %14 = extractvalue %dx.types.ResRet.f32 %13, 0
  %15 = extractvalue %dx.types.ResRet.f32 %13, 1
  %16 = extractvalue %dx.types.ResRet.f32 %13, 2
  %17 = extractvalue %dx.types.ResRet.f32 %13, 3
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %2, i32 8, i32 undef, float %14, float undef, float undef, float undef, i8 1)
  %18 = call %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32 62, %dx.types.Handle %1, %dx.types.Handle %0, float 0.75, float 0.5, float undef, float undef, i32 0, i32 0, i32 undef, float 0)
  %19 = extractvalue %dx.types.ResRet.f32 %18, 0
  %20 = extractvalue %dx.types.ResRet.f32 %18, 1
  %21 = extractvalue %dx.types.ResRet.f32 %18, 2
  %22 = extractvalue %dx.types.ResRet.f32 %18, 3
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %2, i32 12, i32 undef, float %19, float undef, float undef, float undef, i8 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32, %dx.types.Handle, %dx.types.Handle, float, float, float, float, i32, i32, i32, float) #0
declare void @dx.op.bufferStore.f32(i32, %dx.types.Handle, i32, i32, float, float, float, float, i8) #1

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!25}
!dx.entryPoints = !{!32}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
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
!18 = %struct.RWByteAddressBuffer* undef
!19 = !"out"
!20 = i32 11
!21 = !{!1, !18, !19, !1, !16, !0, !20, !8, !8, !8, null}
!22 = !{!17}
!23 = !{!21}
!24 = !{!11}
!25 = !{!22, !23, null, !24}
!26 = i64 16
!27 = i32 4
!28 = !{!0, !0, !0}
!29 = !{!1, !26, !27, !28}
!30 = void ()* @main
!31 = !"main"
!32 = !{!30, !31, null, !25, !29}
=== shader fill_wide ===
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
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float 0.5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float 1.5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float -2)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 3)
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
=== shader binding_array_read ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%struct.SamplerState = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 6, i1 false)
  %1 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %2 = call i32 @dx.op.binary.i32(i32 40, i32 %1, i32 3)
  %3 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 %2, i1 true)
  %4 = call %dx.types.ResRet.f32 @dx.op.textureLoad.f32(i32 66, %dx.types.Handle %3, i32 0, i32 0, i32 0, i32 undef, i32 undef, i32 undef, i32 undef)
  %5 = extractvalue %dx.types.ResRet.f32 %4, 0
  %6 = extractvalue %dx.types.ResRet.f32 %4, 1
  %7 = extractvalue %dx.types.ResRet.f32 %4, 2
  %8 = extractvalue %dx.types.ResRet.f32 %4, 3
  %9 = mul i32 %1, 16
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %0, i32 %9, i32 undef, float %5, float %6, float %7, float %8, i8 15)
  %10 = add i32 6, %1
  %11 = call i32 @dx.op.binary.i32(i32 40, i32 %1, i32 3)
  %12 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 %11, i1 true)
  %13 = urem i32 %1, 2
  %14 = call i32 @dx.op.binary.i32(i32 40, i32 %13, i32 1)
  %15 = add i32 %14, 4
  %16 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 3, i32 0, i32 %15, i1 true)
  %17 = call %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32 62, %dx.types.Handle %12, %dx.types.Handle %16, float 0.5, float 0.5, float undef, float undef, i32 0, i32 0, i32 undef, float 0)
  %18 = extractvalue %dx.types.ResRet.f32 %17, 0
  %19 = extractvalue %dx.types.ResRet.f32 %17, 1
  %20 = extractvalue %dx.types.ResRet.f32 %17, 2
  %21 = extractvalue %dx.types.ResRet.f32 %17, 3
  %22 = mul i32 %10, 16
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %0, i32 %22, i32 undef, float %18, float %19, float %20, float %21, i8 15)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare %dx.types.ResRet.f32 @dx.op.textureLoad.f32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i32) #0
declare void @dx.op.bufferStore.f32(i32, %dx.types.Handle, i32, i32, float, float, float, float, i8) #2
declare %dx.types.ResRet.f32 @dx.op.sampleLevel.f32(i32, %dx.types.Handle, %dx.types.Handle, float, float, float, float, i32, i32, i32, float) #0

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!26}
!dx.entryPoints = !{!32}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = [2 x %struct.SamplerState]* undef
!10 = !"s"
!11 = i32 4
!12 = i32 2
!13 = !{!1, !9, !10, !1, !11, !12, !1, null}
!14 = [4 x %"class.Texture2D<vector<float, 4> >"]* undef
!15 = !"t"
!16 = i32 9
!17 = !{!1, !16}
!18 = !{!1, !14, !15, !1, !1, !11, !12, !1, !17}
!19 = %struct.RWByteAddressBuffer* undef
!20 = !"out"
!21 = i32 11
!22 = !{!1, !19, !20, !1, !6, !0, !21, !8, !8, !8, null}
!23 = !{!18}
!24 = !{!22}
!25 = !{!13}
!26 = !{!23, !24, null, !25}
!27 = i64 16
!28 = !{!6, !0, !0}
!29 = !{!1, !27, !11, !28}
!30 = void ()* @main
!31 = !"main"
!32 = !{!30, !31, null, !26, !29}
=== shader f16_compute ===
; entry main (compute)
%struct.ByteAddressBuffer = type { i32 }
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f16 = type { half, half, half, half, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 1, i1 false)
  %2 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %3 = mul i32 %2, 16
  %4 = call %dx.types.ResRet.f16 @dx.op.rawBufferLoad.f16(i32 139, %dx.types.Handle %0, i32 %3, i32 undef, i8 15, i32 2)
  %5 = extractvalue %dx.types.ResRet.f16 %4, 0
  %6 = extractvalue %dx.types.ResRet.f16 %4, 1
  %7 = extractvalue %dx.types.ResRet.f16 %4, 2
  %8 = extractvalue %dx.types.ResRet.f16 %4, 3
  %9 = add i32 %3, 8
  %10 = call %dx.types.ResRet.f16 @dx.op.rawBufferLoad.f16(i32 139, %dx.types.Handle %0, i32 %9, i32 undef, i8 7, i32 2)
  %11 = extractvalue %dx.types.ResRet.f16 %10, 0
  %12 = extractvalue %dx.types.ResRet.f16 %10, 1
  %13 = extractvalue %dx.types.ResRet.f16 %10, 2
  %14 = fmul half %5, %13
  %15 = fmul half %6, %13
  %16 = fmul half %7, %13
  %17 = fmul half %8, %13
  %18 = fsub half -0, %11
  %19 = fsub half -0, %12
  %20 = fadd half %14, %11
  %21 = fadd half %15, %12
  %22 = fadd half %16, %18
  %23 = fadd half %17, %19
  %24 = fpext half %13 to float
  %25 = fmul float %24, 3
  %26 = fptrunc float %25 to half
  %27 = call half @dx.op.unary.f16(i32 24, half %11)
  %28 = call half @dx.op.unary.f16(i32 24, half %12)
  %29 = call half @dx.op.binary.f16(i32 35, half %22, half %26)
  %30 = call half @dx.op.binary.f16(i32 35, half %23, half %26)
  %31 = mul i32 %2, 32
  call void @dx.op.rawBufferStore.f16(i32 140, %dx.types.Handle %1, i32 %31, i32 undef, half %27, half %28, half %29, half %30, i8 15, i32 2)
  %32 = fpext half %20 to float
  %33 = fpext half %21 to float
  %34 = fpext half %22 to float
  %35 = fpext half %23 to float
  %36 = uitofp i32 %2 to half
  %37 = fpext half %36 to float
  %38 = fmul float %37, 0.25
  %39 = fadd float %35, %38
  %40 = mul i32 %2, 32
  %41 = add i32 %40, 16
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %1, i32 %41, i32 undef, float %32, float %33, float %34, float %39, i8 15)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare %dx.types.ResRet.f16 @dx.op.rawBufferLoad.f16(i32, %dx.types.Handle, i32, i32, i8, i32) #0
declare half @dx.op.unary.f16(i32, half) #1
declare half @dx.op.binary.f16(i32, half, half) #1
declare void @dx.op.rawBufferStore.f16(i32, %dx.types.Handle, i32, i32, half, half, half, half, i8, i32) #2
declare void @dx.op.bufferStore.f32(i32, %dx.types.Handle, i32, i32, float, float, float, float, i8) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!19}
!dx.entryPoints = !{!26}
!0 = i32 1
!1 = i32 2
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = i32 0
!10 = %struct.ByteAddressBuffer* undef
!11 = !"input"
!12 = i32 11
!13 = !{!9, !10, !11, !9, !9, !0, !12, !9, null}
!14 = %struct.RWByteAddressBuffer* undef
!15 = !"output"
!16 = !{!9, !14, !15, !9, !0, !0, !12, !8, !8, !8, null}
!17 = !{!13}
!18 = !{!16}
!19 = !{!17, !18, null, null}
!20 = i64 8388656
!21 = i32 4
!22 = !{!1, !0, !0}
!23 = !{!9, !20, !21, !22}
!24 = void ()* @main
!25 = !"main"
!26 = !{!24, !25, null, !19, !23}
=== shader f16_locations ===
; entry vs (vertex)
define void @vs() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = fptrunc float %0 to half
  %3 = fptrunc float %1 to half
  %4 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %6 = fptrunc float %4 to half
  %7 = fptrunc float %5 to half
  %8 = fpext half %2 to float
  %9 = fpext half %3 to float
  %10 = fadd half %6, %7
  %11 = fmul half %7, 2
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %8)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %9)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  %12 = fpext half %6 to float
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %12)
  %13 = fpext half %10 to float
  %14 = fpext half %11 to float
  call void @dx.op.storeOutput.f32(i32 5, i32 2, i32 0, i8 0, float %13)
  call void @dx.op.storeOutput.f32(i32 5, i32 2, i32 0, i8 1, float %14)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!35}
!0 = i32 1
!1 = i32 2
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"vs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !8}
!10 = i32 0
!11 = !"LOC"
!12 = i8 9
!13 = i8 0
!14 = !{!10}
!15 = i8 2
!16 = !{!10, !11, !12, !13, !14, !13, !0, !15, !10, !13, !9}
!17 = !{!0}
!18 = !{!0, !11, !12, !13, !17, !13, !0, !15, !0, !13, !9}
!19 = !{!16, !18}
!20 = i32 15
!21 = !{!8, !20}
!22 = !"SV_Position"
!23 = i8 3
!24 = i8 4
!25 = !{!10, !22, !12, !23, !14, !24, !0, !24, !10, !13, !21}
!26 = !{!8, !0}
!27 = i8 1
!28 = !{!0, !11, !12, !13, !14, !15, !0, !27, !0, !13, !26}
!29 = !{!1, !11, !12, !13, !17, !15, !0, !15, !1, !13, !9}
!30 = !{!25, !28, !29}
!31 = !{!19, !30, null}
!32 = i64 8388640
!33 = !{!10, !32}
!34 = void ()* @vs
!35 = !{!34, !5, !31, null, !33}
; entry fs (fragment)
define void @fs() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = fptrunc float %0 to half
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 1, i32 undef)
  %4 = fptrunc float %2 to half
  %5 = fptrunc float %3 to half
  %6 = fpext half %1 to float
  %7 = fpext half %4 to float
  %8 = fpext half %5 to float
  %9 = fpext half 1 to float
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %7)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %8)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %9)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!34}
!0 = i32 1
!1 = i32 2
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = i32 0
!11 = !"LOC"
!12 = i8 9
!13 = i8 0
!14 = !{!10}
!15 = i8 2
!16 = i8 1
!17 = !{!10, !11, !12, !13, !14, !15, !0, !16, !0, !13, !9}
!18 = !{!8, !8}
!19 = !{!0}
!20 = !{!0, !11, !12, !13, !19, !15, !0, !15, !1, !13, !18}
!21 = !{!17, !20}
!22 = i32 15
!23 = !{!8, !22}
!24 = !"SV_Target"
!25 = i8 16
!26 = i8 4
!27 = !{!10, !24, !12, !25, !14, !13, !0, !26, !10, !13, !23}
!28 = !{!27}
!29 = !{!21, !28, null}
!30 = i64 8388640
!31 = !{!10, !30}
!32 = void ()* @fs
!33 = !"fs"
!34 = !{!32, !33, !29, null, !31}
=== shader acid_subgroup_quad ===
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
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = call float @dx.op.quadOp.f32(i32 123, float %0, i8 0)
  %6 = call float @dx.op.quadOp.f32(i32 123, float %1, i8 1)
  %7 = call float @dx.op.quadOp.f32(i32 123, float %0, i8 2)
  %8 = call float @dx.op.waveActiveOp.f32(i32 119, float 128, i8 3, i8 0)
  %9 = fdiv float %5, 128
  %10 = fdiv float %6, 128
  %11 = fdiv float %7, 128
  %12 = fdiv float %8, 128
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %9)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %10)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %11)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %12)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare float @dx.op.quadOp.f32(i32, float, i8) #1
declare float @dx.op.waveActiveOp.f32(i32, float, i8, i8) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!28}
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
!24 = i64 524288
!25 = !{!1, !24}
!26 = void ()* @fs
!27 = !"fs"
!28 = !{!26, !27, !23, null, !25}
=== shader acid_subgroup_fallback ===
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
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = fcmp oeq float %0, %0
  %6 = fcmp oeq float %1, %1
  %7 = select i1 %5, float %0, float 0
  %8 = select i1 %6, float %1, float 0
  %9 = call float @dx.op.binary.f32(i32 35, float %7, float 0)
  %10 = call float @dx.op.binary.f32(i32 36, float %9, float 4294967000)
  %11 = call float @dx.op.binary.f32(i32 35, float %8, float 0)
  %12 = call float @dx.op.binary.f32(i32 36, float %11, float 4294967000)
  %13 = fptoui float %10 to i32
  %14 = fptoui float %12 to i32
  %15 = fcmp oge float %7, 4294967300
  %16 = fcmp oge float %8, 4294967300
  %17 = select i1 %15, i32 -1, i32 %13
  %18 = select i1 %16, i32 -1, i32 %14
  %19 = xor i32 %17, 1
  %20 = uitofp i32 %19 to float
  %21 = fadd float %20, 0.5
  %22 = xor i32 %18, 1
  %23 = uitofp i32 %22 to float
  %24 = fadd float %23, 0.5
  %25 = xor i32 %17, 1
  %26 = uitofp i32 %25 to float
  %27 = fadd float %26, 0.5
  %28 = fdiv float %21, 128
  %29 = fdiv float %24, 128
  %30 = fdiv float %27, 128
  %31 = fdiv float 128, 128
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %28)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %29)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %30)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %31)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare float @dx.op.binary.f32(i32, float, float) #0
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
!24 = void ()* @fs
!25 = !"fs"
!26 = !{!24, !25, !23, null, null}
=== shader subgroup_compute ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.fouri32 = type { i32, i32, i32, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %2 = call i32 @dx.op.waveGetLaneIndex(i32 111)
  %3 = call i32 @dx.op.waveGetLaneCount(i32 112)
  %4 = add i32 %1, 1
  %5 = call i32 @dx.op.waveActiveOp.i32(i32 119, i32 %4, i8 0, i8 1)
  %6 = call i32 @dx.op.wavePrefixOp.i32(i32 121, i32 1, i8 0, i8 1)
  %7 = add i32 %6, 1
  %8 = add i32 %1, 1
  %9 = call i32 @dx.op.wavePrefixOp.i32(i32 121, i32 %8, i8 0, i8 1)
  %10 = call i32 @dx.op.waveActiveOp.i32(i32 119, i32 %1, i8 3, i8 1)
  %11 = call i32 @dx.op.waveReadLaneFirst.i32(i32 118, i32 %1)
  %12 = call i32 @dx.op.waveGetLaneIndex(i32 111)
  %13 = xor i32 %12, 1
  %14 = call i32 @dx.op.waveReadLaneAt.i32(i32 117, i32 %1, i32 %13)
  %15 = call i32 @dx.op.waveGetLaneIndex(i32 111)
  %16 = sub i32 %15, 1
  %17 = call i32 @dx.op.waveReadLaneAt.i32(i32 117, i32 %1, i32 %16)
  %18 = call i32 @dx.op.waveGetLaneIndex(i32 111)
  %19 = add i32 %18, 1
  %20 = call i32 @dx.op.waveReadLaneAt.i32(i32 117, i32 %1, i32 %19)
  %21 = urem i32 %2, 2
  %22 = icmp eq i32 %21, 0
  %23 = call %dx.types.fouri32 @dx.op.waveActiveBallot(i32 116, i1 %22)
  %24 = extractvalue %dx.types.fouri32 %23, 0
  %25 = extractvalue %dx.types.fouri32 %23, 1
  %26 = extractvalue %dx.types.fouri32 %23, 2
  %27 = extractvalue %dx.types.fouri32 %23, 3
  %28 = icmp ult i32 %2, %3
  %29 = call i1 @dx.op.waveAllTrue(i32 114, i1 %28)
  %30 = select i1 %29, i32 1, i32 0
  %31 = call i1 @dx.op.waveIsFirstLane(i32 110)
  %32 = select i1 %31, i32 1, i32 0
  %33 = call i32 @dx.op.quadOp.i32(i32 123, i32 %1, i8 0)
  %34 = mul i32 %1, 56
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 %34, i32 undef, i32 %2, i32 %3, i32 %5, i32 %7, i8 15)
  %35 = add i32 %34, 16
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 %35, i32 undef, i32 %9, i32 %10, i32 %11, i32 %14, i8 15)
  %36 = add i32 %34, 32
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 %36, i32 undef, i32 %17, i32 %20, i32 %24, i32 %30, i8 15)
  %37 = add i32 %34, 48
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 %37, i32 undef, i32 %32, i32 %33, i32 undef, i32 undef, i8 3)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare i32 @dx.op.waveGetLaneIndex(i32) #2
declare i32 @dx.op.waveGetLaneCount(i32) #2
declare i32 @dx.op.waveActiveOp.i32(i32, i32, i8, i8) #2
declare i32 @dx.op.wavePrefixOp.i32(i32, i32, i8, i8) #2
declare i32 @dx.op.waveReadLaneFirst.i32(i32, i32) #2
declare i32 @dx.op.waveReadLaneAt.i32(i32, i32, i32) #2
declare %dx.types.fouri32 @dx.op.waveActiveBallot(i32, i1) #2
declare i1 @dx.op.waveAllTrue(i32, i1) #2
declare i1 @dx.op.waveIsFirstLane(i32) #2
declare i32 @dx.op.quadOp.i32(i32, i32, i8) #2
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
!10 = !"out"
!11 = i32 11
!12 = !{!1, !9, !10, !1, !1, !0, !11, !8, !8, !8, null}
!13 = !{!12}
!14 = !{null, !13, null, null}
!15 = i64 524304
!16 = i32 4
!17 = i32 64
!18 = !{!17, !0, !0}
!19 = !{!1, !15, !16, !18}
!20 = void ()* @main
!21 = !"main"
!22 = !{!20, !21, null, !14, !19}
=== shader atomics_storage ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %2 = call i32 @dx.op.groupId.i32(i32 94, i32 0)
  %3 = call i32 @dx.op.groupId.i32(i32 94, i32 1)
  %4 = call i32 @dx.op.groupId.i32(i32 94, i32 2)
  %5 = mul i32 %2, 64
  %6 = add i32 %5, %1
  %7 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 0, i32 0, i32 undef, i32 undef, i32 1)
  %8 = sub i32 0, 1
  %9 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 0, i32 4, i32 undef, i32 undef, i32 %8)
  %10 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 7, i32 8, i32 undef, i32 undef, i32 %6)
  %11 = add i32 %6, 5
  %12 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 6, i32 12, i32 undef, i32 undef, i32 %11)
  %13 = urem i32 %6, 32
  %14 = and i32 %13, 31
  %15 = shl i32 1, %14
  %16 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 2, i32 16, i32 undef, i32 undef, i32 %15)
  %17 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 3, i32 20, i32 undef, i32 undef, i32 %6)
  %18 = urem i32 %6, 32
  %19 = and i32 %18, 31
  %20 = shl i32 1, %19
  %21 = xor i32 %20, -1
  %22 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 1, i32 24, i32 undef, i32 undef, i32 %21)
  %23 = sub i32 %6, 64
  %24 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 5, i32 28, i32 undef, i32 undef, i32 %23)
  %25 = sub i32 %6, 64
  %26 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 4, i32 32, i32 undef, i32 undef, i32 %25)
  %27 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 8, i32 36, i32 undef, i32 undef, i32 %6)
  %28 = icmp eq i32 %1, 2
  br i1 %28, label bb1, label bb2
bb1:
  %29 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 8, i32 40, i32 undef, i32 undef, i32 7)
  br label bb2
bb2:
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare i32 @dx.op.groupId.i32(i32, i32) #1
declare i32 @dx.op.atomicBinOp.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32) #2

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
!10 = !"r"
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
=== shader atomics_compare_exchange ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %2 = call i32 @dx.op.groupId.i32(i32 94, i32 0)
  %3 = call i32 @dx.op.groupId.i32(i32 94, i32 1)
  %4 = call i32 @dx.op.groupId.i32(i32 94, i32 2)
  %5 = mul i32 %2, 64
  %6 = add i32 %5, %1
  %7 = add i32 %6, 1
  %8 = call i32 @dx.op.atomicCompareExchange.i32(i32 79, %dx.types.Handle %0, i32 0, i32 undef, i32 undef, i32 0, i32 %7)
  %9 = icmp eq i32 %8, 0
  br i1 %9, label bb1, label bb2
bb1:
  %10 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 0, i32 4, i32 undef, i32 undef, i32 1)
  br label bb2
bb2:
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare i32 @dx.op.groupId.i32(i32, i32) #1
declare i32 @dx.op.atomicCompareExchange.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32) #2
declare i32 @dx.op.atomicBinOp.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32) #2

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
!10 = !"r"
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
=== shader atomics_workgroup ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }

@w = external addrspace(3) global i32, align 4

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %2 = icmp eq i32 %1, 0
  br i1 %2, label bb1, label bb2
bb1:
  %3 = atomicrmw xchg i32 addrspace(3)* @w, i32 0 seq_cst
  br label bb2
bb2:
  call void @dx.op.barrier(i32 80, i32 9)
  %4 = atomicrmw add i32 addrspace(3)* @w, i32 2 seq_cst
  call void @dx.op.barrier(i32 80, i32 9)
  %5 = icmp eq i32 %1, 0
  br i1 %5, label bb3, label bb4
bb3:
  %6 = atomicrmw or i32 addrspace(3)* @w, i32 0 seq_cst
  %7 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 0, i32 0, i32 undef, i32 undef, i32 %6)
  br label bb4
bb4:
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare void @dx.op.barrier(i32, i32) #2
declare i32 @dx.op.atomicBinOp.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32) #3

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { noduplicate nounwind }
attributes #3 = { nounwind }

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
!10 = !"total"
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
=== shader atomics_uniform_load ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }

@w = external addrspace(3) global i32, align 4

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %2 = icmp eq i32 %1, 0
  br i1 %2, label bb1, label bb2
bb1:
  %3 = atomicrmw xchg i32 addrspace(3)* @w, i32 0 seq_cst
  br label bb2
bb2:
  call void @dx.op.barrier(i32 80, i32 9)
  %4 = atomicrmw add i32 addrspace(3)* @w, i32 3 seq_cst
  call void @dx.op.barrier(i32 80, i32 9)
  %5 = atomicrmw or i32 addrspace(3)* @w, i32 0 seq_cst
  call void @dx.op.barrier(i32 80, i32 9)
  %6 = icmp eq i32 %1, 1
  br i1 %6, label bb3, label bb4
bb3:
  %7 = call i32 @dx.op.atomicBinOp.i32(i32 78, %dx.types.Handle %0, i32 0, i32 0, i32 undef, i32 undef, i32 %5)
  br label bb4
bb4:
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare void @dx.op.barrier(i32, i32) #2
declare i32 @dx.op.atomicBinOp.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32) #3

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { noduplicate nounwind }
attributes #3 = { nounwind }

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
!10 = !"total"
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
=== shader immediates_compute ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%cbuffer.p = type { [1 x <4 x i32>] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 1, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %2 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %0, i32 0)
  %3 = extractvalue %dx.types.CBufRet.i32 %2, 0
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %1, i32 0, i32 undef, i32 %3, i32 undef, i32 undef, i32 undef, i8 1)
  %4 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %0, i32 0)
  %5 = extractvalue %dx.types.CBufRet.i32 %4, 1
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %1, i32 4, i32 undef, i32 %5, i32 undef, i32 undef, i32 undef, i8 1)
  %6 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %0, i32 0)
  %7 = extractvalue %dx.types.CBufRet.i32 %6, 2
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %1, i32 8, i32 undef, i32 %7, i32 undef, i32 undef, i32 undef, i8 1)
  %8 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %0, i32 0)
  %9 = extractvalue %dx.types.CBufRet.i32 %8, 3
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %1, i32 12, i32 undef, i32 %9, i32 undef, i32 undef, i32 undef, i8 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare void @dx.op.bufferStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i8) #1

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!20}
!dx.entryPoints = !{!27}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %cbuffer.p* undef
!10 = !"p"
!11 = i32 8
!12 = i32 16
!13 = !{!1, !9, !10, !11, !0, !0, !12, null}
!14 = %struct.RWByteAddressBuffer* undef
!15 = !"out"
!16 = i32 11
!17 = !{!1, !14, !15, !1, !1, !0, !16, !8, !8, !8, null}
!18 = !{!17}
!19 = !{!13}
!20 = !{null, !18, !19, null}
!21 = i64 16
!22 = i32 4
!23 = !{!0, !0, !0}
!24 = !{!1, !21, !22, !23}
!25 = void ()* @main
!26 = !"main"
!27 = !{!25, !26, null, !20, !24}
=== shader storage_r16unorm ===
; entry main (compute)
%"class.RWTexture2D<float>" = type { float }
%dx.types.Handle = type { i8* }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.threadId.i32(i32 93, i32 0)
  %2 = call i32 @dx.op.threadId.i32(i32 93, i32 1)
  %3 = call i32 @dx.op.threadId.i32(i32 93, i32 2)
  %4 = mul i32 %2, 8
  %5 = add i32 %1, %4
  %6 = mul i32 %5, 1000
  %7 = uitofp i32 %6 to float
  %8 = fdiv float %7, 65535
  call void @dx.op.textureStore.f32(i32 67, %dx.types.Handle %0, i32 %1, i32 %2, i32 undef, float %8, float 0, float 0, float 0, i8 15)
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
=== shader index_points ===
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
  %5 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %6 = extractvalue %dx.types.CBufRet.i32 %2, 1
  %7 = add i32 %5, %6
  %8 = uitofp i32 %4 to float
  %9 = fadd float %8, 0.5
  %10 = fdiv float %9, 8
  %11 = fsub float %10, 1
  %12 = uitofp i32 %7 to float
  %13 = fadd float %12, 0.5
  %14 = fdiv float %13, 2
  %15 = fsub float 1, %14
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %11)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %15)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.i32(i32 5, i32 1, i32 0, i8 0, i32 %4)
  call void @dx.op.storeOutput.i32(i32 5, i32 1, i32 0, i8 1, i32 %7)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2
declare void @dx.op.storeOutput.i32(i32, i32, i32, i8, i32) #2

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
!34 = !{!15, !15}
!35 = !"LOC"
!36 = !{!0, !35, !18, !21, !20, !19, !0, !24, !0, !21, !34}
!37 = !{!33, !36}
!38 = !{!26, !37, null}
!39 = void ()* @vs
!40 = !{!39, !5, !38, !14, null}
; entry fs (fragment)
define void @fs() {
bb0:
  %0 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = uitofp i32 %0 to float
  %3 = uitofp i32 %1 to float
  %4 = fdiv float %2, 255
  %5 = fdiv float %3, 255
  %6 = fdiv float 0, 255
  %7 = fdiv float 255, 255
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %4)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %7)
  ret void
}

declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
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
!9 = !{!8, !8}
!10 = !"LOC"
!11 = i8 5
!12 = i8 0
!13 = !{!1}
!14 = i8 1
!15 = i8 2
!16 = !{!1, !10, !11, !12, !13, !14, !0, !15, !0, !12, !9}
!17 = !{!16}
!18 = i32 15
!19 = !{!8, !18}
!20 = !"SV_Target"
!21 = i8 9
!22 = i8 16
!23 = i8 4
!24 = !{!1, !20, !21, !22, !13, !12, !0, !23, !1, !12, !19}
!25 = !{!24}
!26 = !{!17, !25, null}
!27 = void ()* @fs
!28 = !"fs"
!29 = !{!27, !28, !26, null, null}
=== shader indirect_args ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 0, i32 undef, i32 2, i32 undef, i32 undef, i32 undef, i8 1)
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 4, i32 undef, i32 1, i32 undef, i32 undef, i32 undef, i8 1)
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 8, i32 undef, i32 5, i32 undef, i32 undef, i32 undef, i8 1)
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %0, i32 12, i32 undef, i32 0, i32 undef, i32 undef, i32 undef, i8 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare void @dx.op.bufferStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i8) #1

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!21}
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
!10 = !"args"
!11 = i32 11
!12 = !{!1, !9, !10, !1, !1, !0, !11, !8, !8, !8, null}
!13 = !{!12}
!14 = !{null, !13, null, null}
!15 = i64 16
!16 = i32 4
!17 = !{!0, !0, !0}
!18 = !{!1, !15, !16, !17}
!19 = void ()* @main
!20 = !"main"
!21 = !{!19, !20, null, !14, !18}
=== shader dispatch_size ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%wgz.system = type { [3 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %2 = call i32 @dx.op.groupId.i32(i32 94, i32 0)
  %3 = call i32 @dx.op.groupId.i32(i32 94, i32 1)
  %4 = call i32 @dx.op.groupId.i32(i32 94, i32 2)
  %5 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %0, i32 0)
  %6 = extractvalue %dx.types.CBufRet.i32 %5, 0
  %7 = extractvalue %dx.types.CBufRet.i32 %5, 1
  %8 = extractvalue %dx.types.CBufRet.i32 %5, 2
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %1, i32 0, i32 undef, i32 %6, i32 undef, i32 undef, i32 undef, i8 1)
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %1, i32 4, i32 undef, i32 %7, i32 undef, i32 undef, i32 undef, i8 1)
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %1, i32 8, i32 undef, i32 %8, i32 undef, i32 undef, i32 undef, i8 1)
  %9 = add i32 4, %2
  %10 = mul i32 %3, %6
  %11 = add i32 %9, %10
  %12 = mul i32 %4, %6
  %13 = mul i32 %12, %7
  %14 = add i32 %11, %13
  %15 = mul i32 %14, 4
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %1, i32 %15, i32 undef, i32 1, i32 undef, i32 undef, i32 undef, i8 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.groupId.i32(i32, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare void @dx.op.bufferStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i8) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!20}
!dx.entryPoints = !{!27}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = i32 12
!13 = !{!1, !9, !10, !11, !1, !0, !12, null}
!14 = %struct.RWByteAddressBuffer* undef
!15 = !"out"
!16 = i32 11
!17 = !{!1, !14, !15, !1, !1, !0, !16, !8, !8, !8, null}
!18 = !{!17}
!19 = !{!13}
!20 = !{null, !18, !19, null}
!21 = i64 16
!22 = i32 4
!23 = !{!0, !0, !0}
!24 = !{!1, !21, !22, !23}
!25 = void ()* @main
!26 = !"main"
!27 = !{!25, !26, null, !20, !24}
=== shader acid_int64 ===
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
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = fcmp oeq float %0, %0
  %6 = fcmp oeq float %1, %1
  %7 = select i1 %5, float %0, float 0
  %8 = select i1 %6, float %1, float 0
  %9 = call float @dx.op.binary.f32(i32 35, float %7, float 0)
  %10 = call float @dx.op.binary.f32(i32 36, float %9, float 4294967000)
  %11 = call float @dx.op.binary.f32(i32 35, float %8, float 0)
  %12 = call float @dx.op.binary.f32(i32 36, float %11, float 4294967000)
  %13 = fptoui float %10 to i32
  %14 = fptoui float %12 to i32
  %15 = fcmp oge float %7, 4294967300
  %16 = fcmp oge float %8, 4294967300
  %17 = select i1 %15, i32 -1, i32 %13
  %18 = select i1 %16, i32 -1, i32 %14
  %19 = mul i32 %17, -1640531535
  %20 = add i32 %19, 12345
  %21 = zext i32 %20 to i64
  %22 = mul i32 %18, 40503
  %23 = add i32 %22, 7
  %24 = zext i32 %23 to i64
  %25 = mul i64 %21, %24
  %26 = zext i32 %17 to i64
  %27 = zext i32 36 to i64
  %28 = shl i64 %26, %27
  %29 = add i64 %25, %28
  %30 = zext i32 29 to i64
  %31 = lshr i64 %29, %30
  %32 = xor i64 %29, %31
  %33 = trunc i64 %32 to i32
  %34 = zext i32 32 to i64
  %35 = lshr i64 %32, %34
  %36 = trunc i64 %35 to i32
  %37 = and i32 %33, 255
  %38 = uitofp i32 %37 to float
  %39 = lshr i32 %33, 8
  %40 = and i32 %39, 255
  %41 = uitofp i32 %40 to float
  %42 = and i32 %36, 255
  %43 = uitofp i32 %42 to float
  %44 = fdiv float %38, 255
  %45 = fdiv float %41, 255
  %46 = fdiv float %43, 255
  %47 = fdiv float 255, 255
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %44)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %45)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %46)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %47)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare float @dx.op.binary.f32(i32, float, float) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!28}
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
!24 = i64 1048576
!25 = !{!1, !24}
!26 = void ()* @fs
!27 = !"fs"
!28 = !{!26, !27, !23, null, !25}
=== shader acid_int64_fallback ===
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
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = fcmp oeq float %0, %0
  %6 = fcmp oeq float %1, %1
  %7 = select i1 %5, float %0, float 0
  %8 = select i1 %6, float %1, float 0
  %9 = call float @dx.op.binary.f32(i32 35, float %7, float 0)
  %10 = call float @dx.op.binary.f32(i32 36, float %9, float 4294967000)
  %11 = call float @dx.op.binary.f32(i32 35, float %8, float 0)
  %12 = call float @dx.op.binary.f32(i32 36, float %11, float 4294967000)
  %13 = fptoui float %10 to i32
  %14 = fptoui float %12 to i32
  %15 = fcmp oge float %7, 4294967300
  %16 = fcmp oge float %8, 4294967300
  %17 = select i1 %15, i32 -1, i32 %13
  %18 = select i1 %16, i32 -1, i32 %14
  %19 = mul i32 %17, -1640531535
  %20 = add i32 %19, 12345
  %21 = mul i32 %18, 40503
  %22 = add i32 %21, 7
  %23 = and i32 %20, 65535
  %24 = lshr i32 %20, 16
  %25 = and i32 %22, 65535
  %26 = lshr i32 %22, 16
  %27 = mul i32 %23, %25
  %28 = mul i32 %23, %26
  %29 = mul i32 %24, %25
  %30 = mul i32 %24, %26
  %31 = lshr i32 %27, 16
  %32 = and i32 %28, 65535
  %33 = add i32 %31, %32
  %34 = and i32 %29, 65535
  %35 = add i32 %33, %34
  %36 = and i32 %27, 65535
  %37 = shl i32 %35, 16
  %38 = or i32 %36, %37
  %39 = lshr i32 %28, 16
  %40 = add i32 %30, %39
  %41 = lshr i32 %29, 16
  %42 = add i32 %40, %41
  %43 = lshr i32 %35, 16
  %44 = add i32 %42, %43
  %45 = shl i32 %17, 4
  %46 = add i32 %44, %45
  %47 = lshr i32 %38, 29
  %48 = shl i32 %46, 3
  %49 = or i32 %47, %48
  %50 = xor i32 %38, %49
  %51 = lshr i32 %46, 29
  %52 = xor i32 %46, %51
  %53 = and i32 %50, 255
  %54 = uitofp i32 %53 to float
  %55 = lshr i32 %50, 8
  %56 = and i32 %55, 255
  %57 = uitofp i32 %56 to float
  %58 = and i32 %52, 255
  %59 = uitofp i32 %58 to float
  %60 = fdiv float %54, 255
  %61 = fdiv float %57, 255
  %62 = fdiv float %59, 255
  %63 = fdiv float 255, 255
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %60)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %61)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %62)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float %63)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare float @dx.op.binary.f32(i32, float, float) #0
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
!24 = void ()* @fs
!25 = !"fs"
!26 = !{!24, !25, !23, null, null}
=== shader int64_compute ===
; entry main (compute)
%struct.ByteAddressBuffer = type { i32 }
%cbuffer.k = type { [1 x <4 x i32>] }
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.i32 = type { i32, i32, i32, i32, i32 }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 2, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 0, i1 false)
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 1, i1 false)
  %3 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %4 = mul i32 %3, 48
  %5 = call %dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32 68, %dx.types.Handle %1, i32 %4, i32 undef)
  %6 = extractvalue %dx.types.ResRet.i32 %5, 0
  %7 = extractvalue %dx.types.ResRet.i32 %5, 1
  %8 = extractvalue %dx.types.ResRet.i32 %5, 2
  %9 = extractvalue %dx.types.ResRet.i32 %5, 3
  %10 = add i32 %4, 16
  %11 = call %dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32 68, %dx.types.Handle %1, i32 %10, i32 undef)
  %12 = extractvalue %dx.types.ResRet.i32 %11, 0
  %13 = extractvalue %dx.types.ResRet.i32 %11, 1
  %14 = extractvalue %dx.types.ResRet.i32 %11, 2
  %15 = extractvalue %dx.types.ResRet.i32 %11, 3
  %16 = add i32 %4, 32
  %17 = call %dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32 68, %dx.types.Handle %1, i32 %16, i32 undef)
  %18 = extractvalue %dx.types.ResRet.i32 %17, 0
  %19 = zext i32 %6 to i64
  %20 = zext i32 %7 to i64
  %21 = shl i64 %20, 32
  %22 = or i64 %19, %21
  %23 = zext i32 %8 to i64
  %24 = zext i32 %9 to i64
  %25 = shl i64 %24, 32
  %26 = or i64 %23, %25
  %27 = zext i32 %12 to i64
  %28 = zext i32 %13 to i64
  %29 = shl i64 %28, 32
  %30 = or i64 %27, %29
  %31 = zext i32 %14 to i64
  %32 = zext i32 %15 to i64
  %33 = shl i64 %32, 32
  %34 = or i64 %31, %33
  %35 = or i64 %30, 1
  %36 = add i64 %22, %30
  %37 = mul i64 %22, %34
  %38 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %0, i32 0)
  %39 = extractvalue %dx.types.CBufRet.i32 %38, 0
  %40 = extractvalue %dx.types.CBufRet.i32 %38, 1
  %41 = zext i32 %39 to i64
  %42 = zext i32 %40 to i64
  %43 = shl i64 %42, 32
  %44 = or i64 %41, %43
  %45 = add i64 %37, %44
  %46 = icmp eq i64 %35, 0
  %47 = select i1 %46, i64 1, i64 %35
  %48 = udiv i64 %22, %47
  %49 = icmp eq i64 %35, 0
  %50 = select i1 %49, i64 1, i64 %35
  %51 = urem i64 %22, %50
  %52 = and i32 %18, 63
  %53 = zext i32 %52 to i64
  %54 = shl i64 %22, %53
  %55 = sub i32 64, %18
  %56 = and i32 %55, 63
  %57 = zext i32 %56 to i64
  %58 = lshr i64 %22, %57
  %59 = or i64 %54, %58
  %60 = and i32 %18, 63
  %61 = zext i32 %60 to i64
  %62 = ashr i64 %26, %61
  %63 = sub i64 0, %26
  %64 = zext i32 %18 to i64
  %65 = add i64 %63, %64
  %66 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %0, i32 0)
  %67 = extractvalue %dx.types.CBufRet.i32 %66, 2
  %68 = extractvalue %dx.types.CBufRet.i32 %66, 3
  %69 = zext i32 %67 to i64
  %70 = zext i32 %68 to i64
  %71 = shl i64 %70, 32
  %72 = or i64 %69, %71
  %73 = add i64 %65, %72
  %74 = trunc i64 %22 to i32
  %75 = zext i32 %74 to i64
  %76 = zext i32 32 to i64
  %77 = lshr i64 %22, %76
  %78 = trunc i64 %77 to i32
  %79 = zext i32 %78 to i64
  %80 = mul i64 %75, %79
  %81 = icmp ult i64 %22, %30
  %82 = zext i1 %81 to i32
  %83 = icmp slt i64 %26, 0
  %84 = zext i1 %83 to i32
  %85 = shl i32 %84, 1
  %86 = or i32 %82, %85
  %87 = call i64 @dx.op.binary.i64(i32 39, i64 %22, i64 %30)
  %88 = icmp eq i64 %87, %22
  %89 = zext i1 %88 to i32
  %90 = shl i32 %89, 2
  %91 = or i32 %86, %90
  %92 = sub i64 0, %26
  %93 = call i64 @dx.op.binary.i64(i32 37, i64 %26, i64 %92)
  %94 = icmp sgt i64 %93, 5
  %95 = zext i1 %94 to i32
  %96 = shl i32 %95, 3
  %97 = or i32 %91, %96
  %98 = call i64 @dx.op.binary.i64(i32 37, i64 %26, i64 -3)
  %99 = call i64 @dx.op.binary.i64(i32 38, i64 %98, i64 3)
  %100 = icmp eq i64 %99, 3
  %101 = zext i1 %100 to i32
  %102 = shl i32 %101, 4
  %103 = or i32 %97, %102
  %104 = trunc i64 %22 to i32
  %105 = zext i32 32 to i64
  %106 = lshr i64 %22, %105
  %107 = trunc i64 %106 to i32
  %108 = zext i32 %104 to i64
  %109 = sext i32 %107 to i64
  %110 = sitofp i64 %26 to float
  %111 = uitofp i64 %22 to float
  %112 = fadd float %110, %111
  %113 = mul i32 %3, 112
  %114 = trunc i64 %36 to i32
  %115 = lshr i64 %36, 32
  %116 = trunc i64 %115 to i32
  %117 = trunc i64 %45 to i32
  %118 = lshr i64 %45, 32
  %119 = trunc i64 %118 to i32
  %120 = trunc i64 %48 to i32
  %121 = lshr i64 %48, 32
  %122 = trunc i64 %121 to i32
  %123 = trunc i64 %51 to i32
  %124 = lshr i64 %51, 32
  %125 = trunc i64 %124 to i32
  %126 = trunc i64 %59 to i32
  %127 = lshr i64 %59, 32
  %128 = trunc i64 %127 to i32
  %129 = trunc i64 %62 to i32
  %130 = lshr i64 %62, 32
  %131 = trunc i64 %130 to i32
  %132 = trunc i64 %73 to i32
  %133 = lshr i64 %73, 32
  %134 = trunc i64 %133 to i32
  %135 = trunc i64 %80 to i32
  %136 = lshr i64 %80, 32
  %137 = trunc i64 %136 to i32
  %138 = trunc i64 %108 to i32
  %139 = lshr i64 %108, 32
  %140 = trunc i64 %139 to i32
  %141 = trunc i64 %109 to i32
  %142 = lshr i64 %109, 32
  %143 = trunc i64 %142 to i32
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %2, i32 %113, i32 undef, i32 %114, i32 %116, i32 %117, i32 %119, i8 15)
  %144 = add i32 %113, 16
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %2, i32 %144, i32 undef, i32 %120, i32 %122, i32 %123, i32 %125, i8 15)
  %145 = add i32 %113, 32
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %2, i32 %145, i32 undef, i32 %126, i32 %128, i32 %129, i32 %131, i8 15)
  %146 = add i32 %113, 48
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %2, i32 %146, i32 undef, i32 %132, i32 %134, i32 %135, i32 %137, i8 15)
  %147 = add i32 %113, 64
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %2, i32 %147, i32 undef, i32 %103, i32 undef, i32 undef, i32 undef, i8 1)
  %148 = add i32 %113, 72
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %2, i32 %148, i32 undef, i32 %104, i32 %107, i32 %138, i32 %140, i8 15)
  %149 = add i32 %113, 88
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %2, i32 %149, i32 undef, i32 %141, i32 %143, i32 undef, i32 undef, i8 3)
  %150 = add i32 %113, 96
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %2, i32 %150, i32 undef, float %112, float undef, float undef, float undef, i8 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare %dx.types.ResRet.i32 @dx.op.bufferLoad.i32(i32, %dx.types.Handle, i32, i32) #0
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare i64 @dx.op.binary.i64(i32, i64, i64) #1
declare void @dx.op.bufferStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i8) #2
declare void @dx.op.bufferStore.f32(i32, %dx.types.Handle, i32, i32, float, float, float, float, i8) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!24}
!dx.entryPoints = !{!31}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i1 false
!9 = %cbuffer.k* undef
!10 = !"k"
!11 = i32 2
!12 = i32 16
!13 = !{!1, !9, !10, !1, !11, !0, !12, null}
!14 = %struct.ByteAddressBuffer* undef
!15 = !"input"
!16 = i32 11
!17 = !{!1, !14, !15, !1, !1, !0, !16, !1, null}
!18 = %struct.RWByteAddressBuffer* undef
!19 = !"output"
!20 = !{!1, !18, !19, !1, !0, !0, !16, !8, !8, !8, null}
!21 = !{!17}
!22 = !{!20}
!23 = !{!13}
!24 = !{!21, !22, !23, null}
!25 = i64 1048592
!26 = i32 4
!27 = !{!11, !0, !0}
!28 = !{!1, !25, !26, !27}
!29 = void ()* @main
!30 = !"main"
!31 = !{!29, !30, null, !24, !28}
=== shader int64_atomics_storage ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResBind = type { i32, i32, i32, i8 }
%dx.types.ResourceProperties = type { i32, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandleFromBinding(i32 217, %dx.types.ResBind [i32 0, i32 0, i32 0, i8 1], i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.annotateHandle(i32 216, %dx.types.Handle %0, %dx.types.ResourceProperties [i32 4107, i32 0])
  %2 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %3 = call i32 @dx.op.groupId.i32(i32 94, i32 0)
  %4 = call i32 @dx.op.groupId.i32(i32 94, i32 1)
  %5 = call i32 @dx.op.groupId.i32(i32 94, i32 2)
  %6 = mul i32 %3, 64
  %7 = add i32 %6, %2
  %8 = zext i32 %7 to i64
  %9 = trunc i64 %8 to i32
  %10 = urem i32 %9, 64
  %11 = and i32 %10, 63
  %12 = zext i32 %11 to i64
  %13 = shl i64 1, %12
  %14 = add i64 1099511627776, 1
  %15 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 0, i32 0, i32 undef, i32 undef, i64 %14)
  %16 = sub i64 0, 3
  %17 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 0, i32 8, i32 undef, i32 undef, i64 %16)
  %18 = add i64 1099511627776, %8
  %19 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 7, i32 16, i32 undef, i32 undef, i64 %18)
  %20 = add i64 1099511627776, %8
  %21 = add i64 %20, 5
  %22 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 6, i32 24, i32 undef, i32 undef, i64 %21)
  %23 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 2, i32 32, i32 undef, i32 undef, i64 %13)
  %24 = zext i32 32 to i64
  %25 = shl i64 %8, %24
  %26 = or i64 %25, %8
  %27 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 3, i32 40, i32 undef, i32 undef, i64 %26)
  %28 = xor i64 %13, -1
  %29 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 1, i32 48, i32 undef, i32 undef, i64 %28)
  %30 = sub i64 %8, 64
  %31 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 5, i32 56, i32 undef, i32 undef, i64 %30)
  %32 = sub i64 %8, 64
  %33 = sub i64 %32, 1099511627776
  %34 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 4, i32 64, i32 undef, i32 undef, i64 %33)
  %35 = or i64 1099511627776, %8
  %36 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 8, i32 72, i32 undef, i32 undef, i64 %35)
  %37 = sub i64 %8, 64
  %38 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 0, i32 88, i32 undef, i32 undef, i64 %37)
  %39 = icmp eq i32 %2, 2
  br i1 %39, label bb1, label bb2
bb1:
  %40 = add i64 1099511627776, 7
  %41 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 8, i32 80, i32 undef, i32 undef, i64 %40)
  br label bb2
bb2:
  ret void
}

declare %dx.types.Handle @dx.op.createHandleFromBinding(i32, %dx.types.ResBind, i32, i1) #0
declare %dx.types.Handle @dx.op.annotateHandle(i32, %dx.types.Handle, %dx.types.ResourceProperties) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #0
declare i32 @dx.op.groupId.i32(i32, i32) #0
declare i64 @dx.op.atomicBinOp.i64(i32, %dx.types.Handle, i32, i32, i32, i32, i64) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!6}
!dx.resources = !{!14}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 6
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = !{!5, !1, !1}
!7 = i1 false
!8 = i32 0
!9 = %struct.RWByteAddressBuffer* undef
!10 = !"r"
!11 = i32 11
!12 = !{!8, !9, !10, !8, !8, !0, !11, !7, !7, !7, null}
!13 = !{!12}
!14 = !{null, !13, null, null}
!15 = i64 1048592
!16 = i32 4
!17 = i32 64
!18 = !{!17, !0, !0}
!19 = !{!8, !15, !16, !18}
!20 = void ()* @main
!21 = !"main"
!22 = !{!20, !21, null, !14, !19}
=== shader int64_atomics_compare_exchange ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResBind = type { i32, i32, i32, i8 }
%dx.types.ResourceProperties = type { i32, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandleFromBinding(i32 217, %dx.types.ResBind [i32 0, i32 0, i32 0, i8 1], i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.annotateHandle(i32 216, %dx.types.Handle %0, %dx.types.ResourceProperties [i32 4107, i32 0])
  %2 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %3 = call i32 @dx.op.groupId.i32(i32 94, i32 0)
  %4 = call i32 @dx.op.groupId.i32(i32 94, i32 1)
  %5 = call i32 @dx.op.groupId.i32(i32 94, i32 2)
  %6 = mul i32 %3, 64
  %7 = add i32 %6, %2
  %8 = zext i32 %7 to i64
  %9 = add i64 %8, 1
  %10 = zext i32 33 to i64
  %11 = shl i64 %9, %10
  %12 = call i64 @dx.op.atomicCompareExchange.i64(i32 79, %dx.types.Handle %1, i32 0, i32 undef, i32 undef, i64 0, i64 %11)
  %13 = icmp eq i64 %12, 0
  br i1 %13, label bb1, label bb2
bb1:
  %14 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 0, i32 8, i32 undef, i32 undef, i64 1)
  br label bb2
bb2:
  ret void
}

declare %dx.types.Handle @dx.op.createHandleFromBinding(i32, %dx.types.ResBind, i32, i1) #0
declare %dx.types.Handle @dx.op.annotateHandle(i32, %dx.types.Handle, %dx.types.ResourceProperties) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #0
declare i32 @dx.op.groupId.i32(i32, i32) #0
declare i64 @dx.op.atomicCompareExchange.i64(i32, %dx.types.Handle, i32, i32, i32, i64, i64) #1
declare i64 @dx.op.atomicBinOp.i64(i32, %dx.types.Handle, i32, i32, i32, i32, i64) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!6}
!dx.resources = !{!14}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 6
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = !{!5, !1, !1}
!7 = i1 false
!8 = i32 0
!9 = %struct.RWByteAddressBuffer* undef
!10 = !"r"
!11 = i32 11
!12 = !{!8, !9, !10, !8, !8, !0, !11, !7, !7, !7, null}
!13 = !{!12}
!14 = !{null, !13, null, null}
!15 = i64 1048592
!16 = i32 4
!17 = i32 64
!18 = !{!17, !0, !0}
!19 = !{!8, !15, !16, !18}
!20 = void ()* @main
!21 = !"main"
!22 = !{!20, !21, null, !14, !19}
=== shader int64_atomics_workgroup ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%dx.types.Handle = type { i8* }
%dx.types.ResBind = type { i32, i32, i32, i8 }
%dx.types.ResourceProperties = type { i32, i32 }

@w = external addrspace(3) global i64, align 8

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandleFromBinding(i32 217, %dx.types.ResBind [i32 0, i32 0, i32 0, i8 1], i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.annotateHandle(i32 216, %dx.types.Handle %0, %dx.types.ResourceProperties [i32 4107, i32 0])
  %2 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %3 = icmp eq i32 %2, 0
  br i1 %3, label bb1, label bb2
bb1:
  %4 = atomicrmw xchg i64 addrspace(3)* @w, i64 0 seq_cst
  br label bb2
bb2:
  call void @dx.op.barrier(i32 80, i32 9)
  %5 = atomicrmw add i64 addrspace(3)* @w, i64 8589934592 seq_cst
  call void @dx.op.barrier(i32 80, i32 9)
  %6 = icmp eq i32 %2, 0
  br i1 %6, label bb3, label bb4
bb3:
  %7 = atomicrmw or i64 addrspace(3)* @w, i64 0 seq_cst
  %8 = call i64 @dx.op.atomicBinOp.i64(i32 78, %dx.types.Handle %1, i32 0, i32 0, i32 undef, i32 undef, i64 %7)
  br label bb4
bb4:
  ret void
}

declare %dx.types.Handle @dx.op.createHandleFromBinding(i32, %dx.types.ResBind, i32, i1) #0
declare %dx.types.Handle @dx.op.annotateHandle(i32, %dx.types.Handle, %dx.types.ResourceProperties) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #0
declare void @dx.op.barrier(i32, i32) #1
declare i64 @dx.op.atomicBinOp.i64(i32, %dx.types.Handle, i32, i32, i32, i32, i64) #2

attributes #0 = { nounwind readnone }
attributes #1 = { noduplicate nounwind }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!6}
!dx.resources = !{!14}
!dx.entryPoints = !{!22}
!0 = i32 1
!1 = i32 6
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = !{!5, !1, !1}
!7 = i1 false
!8 = i32 0
!9 = %struct.RWByteAddressBuffer* undef
!10 = !"total"
!11 = i32 11
!12 = !{!8, !9, !10, !8, !8, !0, !11, !7, !7, !7, null}
!13 = !{!12}
!14 = !{null, !13, null, null}
!15 = i64 269484048
!16 = i32 4
!17 = i32 64
!18 = !{!17, !0, !0}
!19 = !{!8, !15, !16, !18}
!20 = void ()* @main
!21 = !"main"
!22 = !{!20, !21, null, !14, !19}
