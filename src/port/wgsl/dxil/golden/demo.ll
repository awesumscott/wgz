=== shader 0 ===
; entry vs (vertex)
%cbuffer.u = type { [1 x <4 x i32>] }
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }
%dx.types.CBufRet.f32 = type { float, float, float, float }

define void @vs() {
bb0:
  %0 = alloca [6 x float], align 4
  %1 = alloca [9 x float], align 4
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %3 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 1, i32 0, i1 false)
  %4 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %5 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %3, i32 0)
  %6 = extractvalue %dx.types.CBufRet.i32 %5, 0
  %7 = add i32 %4, %6
  %8 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 0
  store float 0, float* %8, align 4
  %9 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 1
  store float 0.6, float* %9, align 4
  %10 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 2
  store float -0.6, float* %10, align 4
  %11 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 3
  store float -0.5, float* %11, align 4
  %12 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 4
  store float 0.6, float* %12, align 4
  %13 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 5
  store float -0.5, float* %13, align 4
  %14 = getelementptr [9 x float], [9 x float]* %1, i32 0, i32 0
  store float 1, float* %14, align 4
  %15 = getelementptr [9 x float], [9 x float]* %1, i32 0, i32 1
  store float 0.2, float* %15, align 4
  %16 = getelementptr [9 x float], [9 x float]* %1, i32 0, i32 2
  store float 0.2, float* %16, align 4
  %17 = getelementptr [9 x float], [9 x float]* %1, i32 0, i32 3
  store float 0.2, float* %17, align 4
  %18 = getelementptr [9 x float], [9 x float]* %1, i32 0, i32 4
  store float 1, float* %18, align 4
  %19 = getelementptr [9 x float], [9 x float]* %1, i32 0, i32 5
  store float 0.2, float* %19, align 4
  %20 = getelementptr [9 x float], [9 x float]* %1, i32 0, i32 6
  store float 0.3, float* %20, align 4
  %21 = getelementptr [9 x float], [9 x float]* %1, i32 0, i32 7
  store float 0.4, float* %21, align 4
  %22 = getelementptr [9 x float], [9 x float]* %1, i32 0, i32 8
  store float 1, float* %22, align 4
  %23 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %2, i32 0)
  %24 = extractvalue %dx.types.CBufRet.f32 %23, 3
  %25 = call float @dx.op.unary.f32(i32 13, float %24)
  %26 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %2, i32 0)
  %27 = extractvalue %dx.types.CBufRet.f32 %26, 3
  %28 = call float @dx.op.unary.f32(i32 12, float %27)
  %29 = call i32 @dx.op.binary.i32(i32 40, i32 %7, i32 2)
  %30 = mul i32 %29, 2
  %31 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %30
  %32 = load float, float* %31, align 4
  %33 = fmul float %32, %28
  %34 = call i32 @dx.op.binary.i32(i32 40, i32 %7, i32 2)
  %35 = mul i32 %34, 2
  %36 = add i32 %35, 1
  %37 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %36
  %38 = load float, float* %37, align 4
  %39 = fmul float %38, %25
  %40 = fsub float %33, %39
  %41 = call i32 @dx.op.binary.i32(i32 40, i32 %7, i32 2)
  %42 = mul i32 %41, 2
  %43 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %42
  %44 = load float, float* %43, align 4
  %45 = fmul float %44, %25
  %46 = call i32 @dx.op.binary.i32(i32 40, i32 %7, i32 2)
  %47 = mul i32 %46, 2
  %48 = add i32 %47, 1
  %49 = getelementptr [6 x float], [6 x float]* %0, i32 0, i32 %48
  %50 = load float, float* %49, align 4
  %51 = fmul float %50, %28
  %52 = fadd float %45, %51
  %53 = fmul float %40, 0.5
  %54 = fmul float %52, 0.5
  %55 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %2, i32 0)
  %56 = extractvalue %dx.types.CBufRet.f32 %55, 2
  %57 = fdiv float %53, %56
  %58 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %2, i32 0)
  %59 = extractvalue %dx.types.CBufRet.f32 %58, 0
  %60 = fadd float %57, %59
  %61 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %2, i32 0)
  %62 = extractvalue %dx.types.CBufRet.f32 %61, 1
  %63 = fadd float %54, %62
  %64 = call i32 @dx.op.binary.i32(i32 40, i32 %7, i32 2)
  %65 = mul i32 %64, 3
  %66 = getelementptr [9 x float], [9 x float]* %1, i32 0, i32 %65
  %67 = load float, float* %66, align 4
  %68 = mul i32 %64, 3
  %69 = add i32 %68, 1
  %70 = getelementptr [9 x float], [9 x float]* %1, i32 0, i32 %69
  %71 = load float, float* %70, align 4
  %72 = mul i32 %64, 3
  %73 = add i32 %72, 2
  %74 = getelementptr [9 x float], [9 x float]* %1, i32 0, i32 %73
  %75 = load float, float* %74, align 4
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %60)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %63)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 1)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float %67)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 1, float %71)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 2, float %75)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0
declare %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32, %dx.types.Handle, i32) #0
declare float @dx.op.unary.f32(i32, float) #1
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #2

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }
attributes #2 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!18}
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
!9 = %cbuffer.u* undef
!10 = !"u"
!11 = i32 16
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
!35 = i32 7
!36 = !{!19, !35}
!37 = !"LOC"
!38 = i8 2
!39 = !{!0, !37, !31, !25, !24, !38, !0, !32, !0, !25, !36}
!40 = !{!34, !39}
!41 = !{!27, !40, null}
!42 = void ()* @vs
!43 = !{!42, !5, !41, !18, null}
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
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float %5)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float %6)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float %7)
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
!11 = !"SV_Position"
!12 = i8 9
!13 = i8 3
!14 = !{!1}
!15 = i8 4
!16 = i8 0
!17 = !{!1, !11, !12, !13, !14, !15, !0, !15, !1, !16, !10}
!18 = i32 7
!19 = !{!8, !18}
!20 = !"LOC"
!21 = i8 2
!22 = !{!0, !20, !12, !16, !14, !21, !0, !13, !0, !16, !19}
!23 = !{!17, !22}
!24 = !"SV_Target"
!25 = i8 16
!26 = !{!1, !24, !12, !25, !14, !16, !0, !15, !1, !16, !10}
!27 = !{!26}
!28 = !{!23, !27, null}
!29 = void ()* @fs
!30 = !"fs"
!31 = !{!29, !30, !28, null, null}
