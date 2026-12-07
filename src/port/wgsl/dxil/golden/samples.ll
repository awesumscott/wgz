=== uniform layouts ===
; entry main (compute)
%cbuffer.u = type { [8 x <4 x i32>] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.f32 = type { float, float, float, float }

define void @main() {
bb0:
  %0 = alloca float, align 4
  %1 = alloca [4 x float], align 4
  %2 = alloca [9 x float], align 4
  %3 = alloca [8 x float], align 4
  %4 = alloca [3 x float], align 4
  %5 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %6 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %5, i32 0)
  %7 = extractvalue %dx.types.CBufRet.f32 %6, 0
  %8 = extractvalue %dx.types.CBufRet.f32 %6, 2
  %9 = extractvalue %dx.types.CBufRet.f32 %6, 3
  %10 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %5, i32 1)
  %11 = extractvalue %dx.types.CBufRet.f32 %10, 0
  %12 = extractvalue %dx.types.CBufRet.f32 %10, 1
  %13 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %5, i32 2)
  %14 = extractvalue %dx.types.CBufRet.f32 %13, 0
  %15 = extractvalue %dx.types.CBufRet.f32 %13, 1
  %16 = extractvalue %dx.types.CBufRet.f32 %13, 2
  %17 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %5, i32 3)
  %18 = extractvalue %dx.types.CBufRet.f32 %17, 0
  %19 = extractvalue %dx.types.CBufRet.f32 %17, 1
  %20 = extractvalue %dx.types.CBufRet.f32 %17, 2
  %21 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %5, i32 4)
  %22 = extractvalue %dx.types.CBufRet.f32 %21, 0
  %23 = extractvalue %dx.types.CBufRet.f32 %21, 1
  %24 = extractvalue %dx.types.CBufRet.f32 %21, 2
  %25 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %5, i32 5)
  %26 = extractvalue %dx.types.CBufRet.f32 %25, 0
  %27 = extractvalue %dx.types.CBufRet.f32 %25, 1
  %28 = extractvalue %dx.types.CBufRet.f32 %25, 2
  %29 = extractvalue %dx.types.CBufRet.f32 %25, 3
  %30 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %5, i32 6)
  %31 = extractvalue %dx.types.CBufRet.f32 %30, 0
  %32 = extractvalue %dx.types.CBufRet.f32 %30, 1
  %33 = extractvalue %dx.types.CBufRet.f32 %30, 2
  %34 = extractvalue %dx.types.CBufRet.f32 %30, 3
  %35 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %5, i32 7)
  %36 = extractvalue %dx.types.CBufRet.f32 %35, 0
  %37 = extractvalue %dx.types.CBufRet.f32 %35, 1
  %38 = extractvalue %dx.types.CBufRet.f32 %35, 2
  store float %7, float* %0, align 4
  %39 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 0
  store float %8, float* %39, align 4
  %40 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 1
  store float %9, float* %40, align 4
  %41 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 2
  store float %11, float* %41, align 4
  %42 = getelementptr [4 x float], [4 x float]* %1, i32 0, i32 3
  store float %12, float* %42, align 4
  %43 = getelementptr [9 x float], [9 x float]* %2, i32 0, i32 0
  store float %14, float* %43, align 4
  %44 = getelementptr [9 x float], [9 x float]* %2, i32 0, i32 1
  store float %15, float* %44, align 4
  %45 = getelementptr [9 x float], [9 x float]* %2, i32 0, i32 2
  store float %16, float* %45, align 4
  %46 = getelementptr [9 x float], [9 x float]* %2, i32 0, i32 3
  store float %18, float* %46, align 4
  %47 = getelementptr [9 x float], [9 x float]* %2, i32 0, i32 4
  store float %19, float* %47, align 4
  %48 = getelementptr [9 x float], [9 x float]* %2, i32 0, i32 5
  store float %20, float* %48, align 4
  %49 = getelementptr [9 x float], [9 x float]* %2, i32 0, i32 6
  store float %22, float* %49, align 4
  %50 = getelementptr [9 x float], [9 x float]* %2, i32 0, i32 7
  store float %23, float* %50, align 4
  %51 = getelementptr [9 x float], [9 x float]* %2, i32 0, i32 8
  store float %24, float* %51, align 4
  %52 = getelementptr [8 x float], [8 x float]* %3, i32 0, i32 0
  store float %26, float* %52, align 4
  %53 = getelementptr [8 x float], [8 x float]* %3, i32 0, i32 1
  store float %27, float* %53, align 4
  %54 = getelementptr [8 x float], [8 x float]* %3, i32 0, i32 2
  store float %28, float* %54, align 4
  %55 = getelementptr [8 x float], [8 x float]* %3, i32 0, i32 3
  store float %29, float* %55, align 4
  %56 = getelementptr [8 x float], [8 x float]* %3, i32 0, i32 4
  store float %31, float* %56, align 4
  %57 = getelementptr [8 x float], [8 x float]* %3, i32 0, i32 5
  store float %32, float* %57, align 4
  %58 = getelementptr [8 x float], [8 x float]* %3, i32 0, i32 6
  store float %33, float* %58, align 4
  %59 = getelementptr [8 x float], [8 x float]* %3, i32 0, i32 7
  store float %34, float* %59, align 4
  %60 = getelementptr [3 x float], [3 x float]* %4, i32 0, i32 0
  store float %36, float* %60, align 4
  %61 = getelementptr [3 x float], [3 x float]* %4, i32 0, i32 1
  store float %37, float* %61, align 4
  %62 = getelementptr [3 x float], [3 x float]* %4, i32 0, i32 2
  store float %38, float* %62, align 4
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32, %dx.types.Handle, i32) #0

attributes #0 = { nounwind readonly }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!20}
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
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 4
!16 = !{!0, !0, !0}
!17 = !{!15, !16}
!18 = void ()* @main
!19 = !"main"
!20 = !{!18, !19, null, !14, !17}
=== storage buffers, wrapped and struct roots, read and read_write ===
; entry main (compute)
%struct.RWByteAddressBuffer = type { i32 }
%struct.ByteAddressBuffer = type { i32 }
%cbuffer.uv = type { [1 x <4 x i32>] }
%dx.types.Handle = type { i8* }
%dx.types.ResRet.f32 = type { float, float, float, float, i32 }
%dx.types.CBufRet.f32 = type { float, float, float, float }

define void @main() {
bb0:
  %0 = alloca [2 x float], align 4
  %1 = alloca float, align 4
  %2 = getelementptr [2 x float], [2 x float]* %0, i32 0, i32 0
  store float 0, float* %2, align 4
  %3 = getelementptr [2 x float], [2 x float]* %0, i32 0, i32 1
  store float 0, float* %3, align 4
  store float 0, float* %1, align 4
  %4 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 4, i1 false)
  %5 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 2, i1 false)
  %6 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 0, i32 0, i1 false)
  %7 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 1, i32 1, i1 false)
  %8 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 1, i32 2, i32 3, i1 false)
  %9 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %10 = call %dx.types.ResRet.f32 @dx.op.bufferLoad.f32(i32 68, %dx.types.Handle %6, i32 0, i32 undef)
  %11 = extractvalue %dx.types.ResRet.f32 %10, 0
  %12 = extractvalue %dx.types.ResRet.f32 %10, 1
  %13 = extractvalue %dx.types.ResRet.f32 %10, 2
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %7, i32 0, i32 undef, float %11, float %12, float %13, float undef, i8 7)
  %14 = call %dx.types.ResRet.f32 @dx.op.bufferLoad.f32(i32 68, %dx.types.Handle %6, i32 0, i32 undef)
  %15 = extractvalue %dx.types.ResRet.f32 %14, 0
  %16 = extractvalue %dx.types.ResRet.f32 %14, 1
  %17 = extractvalue %dx.types.ResRet.f32 %14, 2
  %18 = getelementptr [2 x float], [2 x float]* %0, i32 0, i32 0
  store float %15, float* %18, align 4
  %19 = getelementptr [2 x float], [2 x float]* %0, i32 0, i32 1
  store float %16, float* %19, align 4
  store float %17, float* %1, align 4
  %20 = getelementptr [2 x float], [2 x float]* %0, i32 0, i32 0
  %21 = load float, float* %20, align 4
  %22 = getelementptr [2 x float], [2 x float]* %0, i32 0, i32 1
  %23 = load float, float* %22, align 4
  %24 = load float, float* %1, align 4
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %6, i32 0, i32 undef, float %21, float %23, float %24, float undef, i8 7)
  %25 = call %dx.types.ResRet.f32 @dx.op.bufferLoad.f32(i32 68, %dx.types.Handle %6, i32 0, i32 undef)
  %26 = extractvalue %dx.types.ResRet.f32 %25, 0
  %27 = extractvalue %dx.types.ResRet.f32 %25, 1
  %28 = extractvalue %dx.types.ResRet.f32 %25, 2
  call void @dx.op.bufferStore.f32(i32 69, %dx.types.Handle %7, i32 0, i32 undef, float %26, float %27, float %28, float undef, i8 7)
  %29 = call %dx.types.ResRet.f32 @dx.op.bufferLoad.f32(i32 68, %dx.types.Handle %5, i32 16, i32 undef)
  %30 = extractvalue %dx.types.ResRet.f32 %29, 0
  %31 = extractvalue %dx.types.ResRet.f32 %29, 1
  %32 = extractvalue %dx.types.ResRet.f32 %29, 2
  %33 = extractvalue %dx.types.ResRet.f32 %29, 3
  %34 = mul i32 %9, 4
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %8, i32 %34, i32 undef, i32 3, i32 undef, i32 undef, i32 undef, i8 1)
  %35 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %4, i32 0)
  %36 = extractvalue %dx.types.CBufRet.f32 %35, 0
  %37 = extractvalue %dx.types.CBufRet.f32 %35, 1
  %38 = extractvalue %dx.types.CBufRet.f32 %35, 2
  %39 = extractvalue %dx.types.CBufRet.f32 %35, 3
  call void @dx.op.bufferStore.i32(i32 69, %dx.types.Handle %8, i32 0, i32 undef, i32 1, i32 undef, i32 undef, i32 undef, i8 1)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare %dx.types.ResRet.f32 @dx.op.bufferLoad.f32(i32, %dx.types.Handle, i32, i32) #0
declare void @dx.op.bufferStore.f32(i32, %dx.types.Handle, i32, i32, float, float, float, float, i8) #2
declare void @dx.op.bufferStore.i32(i32, %dx.types.Handle, i32, i32, i32, i32, i32, i32, i8) #2
declare %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32, %dx.types.Handle, i32) #0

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
!9 = %cbuffer.uv* undef
!10 = !"uv"
!11 = i32 4
!12 = i32 16
!13 = !{!1, !9, !10, !1, !11, !0, !12, null}
!14 = %struct.ByteAddressBuffer* undef
!15 = !"r"
!16 = i32 2
!17 = i32 11
!18 = !{!1, !14, !15, !1, !16, !0, !17, !1, null}
!19 = %struct.RWByteAddressBuffer* undef
!20 = !"src"
!21 = !{!1, !19, !20, !1, !1, !0, !17, !8, !8, !8, null}
!22 = !"dst"
!23 = !{!0, !19, !22, !1, !0, !0, !17, !8, !8, !8, null}
!24 = !"w"
!25 = i32 3
!26 = !{!16, !19, !24, !1, !25, !0, !17, !8, !8, !8, null}
!27 = !{!18}
!28 = !{!21, !23, !26}
!29 = !{!13}
!30 = !{!27, !28, !29, null}
!31 = i64 16
!32 = !{!0, !0, !0}
!33 = !{!1, !31, !11, !32}
!34 = void ()* @main
!35 = !"main"
!36 = !{!34, !35, null, !30, !33}
=== private variables, constants of every type ===
; entry main (compute)
define void @main() {
bb0:
  %0 = alloca [3 x i32], align 4
  %1 = alloca [100 x float], align 4
  %2 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 0
  store i32 1, i32* %2, align 4
  %3 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 1
  store i32 2, i32* %3, align 4
  %4 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 2
  store i32 3, i32* %4, align 4
  %5 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 0
  store float 0, float* %5, align 4
  %6 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 1
  store float 0, float* %6, align 4
  %7 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 2
  store float 0, float* %7, align 4
  %8 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 3
  store float 0, float* %8, align 4
  %9 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 4
  store float 0, float* %9, align 4
  %10 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 5
  store float 0, float* %10, align 4
  %11 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 6
  store float 0, float* %11, align 4
  %12 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 7
  store float 0, float* %12, align 4
  %13 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 8
  store float 0, float* %13, align 4
  %14 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 9
  store float 0, float* %14, align 4
  %15 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 10
  store float 0, float* %15, align 4
  %16 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 11
  store float 0, float* %16, align 4
  %17 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 12
  store float 0, float* %17, align 4
  %18 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 13
  store float 0, float* %18, align 4
  %19 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 14
  store float 0, float* %19, align 4
  %20 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 15
  store float 0, float* %20, align 4
  %21 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 16
  store float 0, float* %21, align 4
  %22 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 17
  store float 0, float* %22, align 4
  %23 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 18
  store float 0, float* %23, align 4
  %24 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 19
  store float 0, float* %24, align 4
  %25 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 20
  store float 0, float* %25, align 4
  %26 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 21
  store float 0, float* %26, align 4
  %27 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 22
  store float 0, float* %27, align 4
  %28 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 23
  store float 0, float* %28, align 4
  %29 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 24
  store float 0, float* %29, align 4
  %30 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 25
  store float 0, float* %30, align 4
  %31 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 26
  store float 0, float* %31, align 4
  %32 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 27
  store float 0, float* %32, align 4
  %33 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 28
  store float 0, float* %33, align 4
  %34 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 29
  store float 0, float* %34, align 4
  %35 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 30
  store float 0, float* %35, align 4
  %36 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 31
  store float 0, float* %36, align 4
  %37 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 32
  store float 0, float* %37, align 4
  %38 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 33
  store float 0, float* %38, align 4
  %39 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 34
  store float 0, float* %39, align 4
  %40 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 35
  store float 0, float* %40, align 4
  %41 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 36
  store float 0, float* %41, align 4
  %42 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 37
  store float 0, float* %42, align 4
  %43 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 38
  store float 0, float* %43, align 4
  %44 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 39
  store float 0, float* %44, align 4
  %45 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 40
  store float 0, float* %45, align 4
  %46 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 41
  store float 0, float* %46, align 4
  %47 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 42
  store float 0, float* %47, align 4
  %48 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 43
  store float 0, float* %48, align 4
  %49 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 44
  store float 0, float* %49, align 4
  %50 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 45
  store float 0, float* %50, align 4
  %51 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 46
  store float 0, float* %51, align 4
  %52 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 47
  store float 0, float* %52, align 4
  %53 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 48
  store float 0, float* %53, align 4
  %54 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 49
  store float 0, float* %54, align 4
  %55 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 50
  store float 0, float* %55, align 4
  %56 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 51
  store float 0, float* %56, align 4
  %57 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 52
  store float 0, float* %57, align 4
  %58 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 53
  store float 0, float* %58, align 4
  %59 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 54
  store float 0, float* %59, align 4
  %60 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 55
  store float 0, float* %60, align 4
  %61 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 56
  store float 0, float* %61, align 4
  %62 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 57
  store float 0, float* %62, align 4
  %63 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 58
  store float 0, float* %63, align 4
  %64 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 59
  store float 0, float* %64, align 4
  %65 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 60
  store float 0, float* %65, align 4
  %66 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 61
  store float 0, float* %66, align 4
  %67 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 62
  store float 0, float* %67, align 4
  %68 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 63
  store float 0, float* %68, align 4
  %69 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 64
  store float 0, float* %69, align 4
  %70 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 65
  store float 0, float* %70, align 4
  %71 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 66
  store float 0, float* %71, align 4
  %72 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 67
  store float 0, float* %72, align 4
  %73 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 68
  store float 0, float* %73, align 4
  %74 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 69
  store float 0, float* %74, align 4
  %75 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 70
  store float 0, float* %75, align 4
  %76 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 71
  store float 0, float* %76, align 4
  %77 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 72
  store float 0, float* %77, align 4
  %78 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 73
  store float 0, float* %78, align 4
  %79 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 74
  store float 0, float* %79, align 4
  %80 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 75
  store float 0, float* %80, align 4
  %81 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 76
  store float 0, float* %81, align 4
  %82 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 77
  store float 0, float* %82, align 4
  %83 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 78
  store float 0, float* %83, align 4
  %84 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 79
  store float 0, float* %84, align 4
  %85 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 80
  store float 0, float* %85, align 4
  %86 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 81
  store float 0, float* %86, align 4
  %87 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 82
  store float 0, float* %87, align 4
  %88 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 83
  store float 0, float* %88, align 4
  %89 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 84
  store float 0, float* %89, align 4
  %90 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 85
  store float 0, float* %90, align 4
  %91 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 86
  store float 0, float* %91, align 4
  %92 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 87
  store float 0, float* %92, align 4
  %93 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 88
  store float 0, float* %93, align 4
  %94 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 89
  store float 0, float* %94, align 4
  %95 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 90
  store float 0, float* %95, align 4
  %96 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 91
  store float 0, float* %96, align 4
  %97 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 92
  store float 0, float* %97, align 4
  %98 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 93
  store float 0, float* %98, align 4
  %99 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 94
  store float 0, float* %99, align 4
  %100 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 95
  store float 0, float* %100, align 4
  %101 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 96
  store float 0, float* %101, align 4
  %102 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 97
  store float 0, float* %102, align 4
  %103 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 98
  store float 0, float* %103, align 4
  %104 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 99
  store float 0, float* %104, align 4
  %105 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 0
  %106 = load i32, i32* %105, align 4
  %107 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 1
  %108 = load i32, i32* %107, align 4
  %109 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 2
  %110 = load i32, i32* %109, align 4
  %111 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 0
  store i32 %106, i32* %111, align 4
  %112 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 1
  store i32 %108, i32* %112, align 4
  %113 = getelementptr [3 x i32], [3 x i32]* %0, i32 0, i32 2
  store i32 %110, i32* %113, align 4
  %114 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 0
  %115 = load float, float* %114, align 4
  %116 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 1
  %117 = load float, float* %116, align 4
  %118 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 2
  %119 = load float, float* %118, align 4
  %120 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 3
  %121 = load float, float* %120, align 4
  %122 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 4
  %123 = load float, float* %122, align 4
  %124 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 5
  %125 = load float, float* %124, align 4
  %126 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 6
  %127 = load float, float* %126, align 4
  %128 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 7
  %129 = load float, float* %128, align 4
  %130 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 8
  %131 = load float, float* %130, align 4
  %132 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 9
  %133 = load float, float* %132, align 4
  %134 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 10
  %135 = load float, float* %134, align 4
  %136 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 11
  %137 = load float, float* %136, align 4
  %138 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 12
  %139 = load float, float* %138, align 4
  %140 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 13
  %141 = load float, float* %140, align 4
  %142 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 14
  %143 = load float, float* %142, align 4
  %144 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 15
  %145 = load float, float* %144, align 4
  %146 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 16
  %147 = load float, float* %146, align 4
  %148 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 17
  %149 = load float, float* %148, align 4
  %150 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 18
  %151 = load float, float* %150, align 4
  %152 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 19
  %153 = load float, float* %152, align 4
  %154 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 20
  %155 = load float, float* %154, align 4
  %156 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 21
  %157 = load float, float* %156, align 4
  %158 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 22
  %159 = load float, float* %158, align 4
  %160 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 23
  %161 = load float, float* %160, align 4
  %162 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 24
  %163 = load float, float* %162, align 4
  %164 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 25
  %165 = load float, float* %164, align 4
  %166 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 26
  %167 = load float, float* %166, align 4
  %168 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 27
  %169 = load float, float* %168, align 4
  %170 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 28
  %171 = load float, float* %170, align 4
  %172 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 29
  %173 = load float, float* %172, align 4
  %174 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 30
  %175 = load float, float* %174, align 4
  %176 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 31
  %177 = load float, float* %176, align 4
  %178 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 32
  %179 = load float, float* %178, align 4
  %180 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 33
  %181 = load float, float* %180, align 4
  %182 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 34
  %183 = load float, float* %182, align 4
  %184 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 35
  %185 = load float, float* %184, align 4
  %186 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 36
  %187 = load float, float* %186, align 4
  %188 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 37
  %189 = load float, float* %188, align 4
  %190 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 38
  %191 = load float, float* %190, align 4
  %192 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 39
  %193 = load float, float* %192, align 4
  %194 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 40
  %195 = load float, float* %194, align 4
  %196 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 41
  %197 = load float, float* %196, align 4
  %198 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 42
  %199 = load float, float* %198, align 4
  %200 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 43
  %201 = load float, float* %200, align 4
  %202 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 44
  %203 = load float, float* %202, align 4
  %204 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 45
  %205 = load float, float* %204, align 4
  %206 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 46
  %207 = load float, float* %206, align 4
  %208 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 47
  %209 = load float, float* %208, align 4
  %210 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 48
  %211 = load float, float* %210, align 4
  %212 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 49
  %213 = load float, float* %212, align 4
  %214 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 50
  %215 = load float, float* %214, align 4
  %216 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 51
  %217 = load float, float* %216, align 4
  %218 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 52
  %219 = load float, float* %218, align 4
  %220 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 53
  %221 = load float, float* %220, align 4
  %222 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 54
  %223 = load float, float* %222, align 4
  %224 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 55
  %225 = load float, float* %224, align 4
  %226 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 56
  %227 = load float, float* %226, align 4
  %228 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 57
  %229 = load float, float* %228, align 4
  %230 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 58
  %231 = load float, float* %230, align 4
  %232 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 59
  %233 = load float, float* %232, align 4
  %234 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 60
  %235 = load float, float* %234, align 4
  %236 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 61
  %237 = load float, float* %236, align 4
  %238 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 62
  %239 = load float, float* %238, align 4
  %240 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 63
  %241 = load float, float* %240, align 4
  %242 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 64
  %243 = load float, float* %242, align 4
  %244 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 65
  %245 = load float, float* %244, align 4
  %246 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 66
  %247 = load float, float* %246, align 4
  %248 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 67
  %249 = load float, float* %248, align 4
  %250 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 68
  %251 = load float, float* %250, align 4
  %252 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 69
  %253 = load float, float* %252, align 4
  %254 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 70
  %255 = load float, float* %254, align 4
  %256 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 71
  %257 = load float, float* %256, align 4
  %258 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 72
  %259 = load float, float* %258, align 4
  %260 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 73
  %261 = load float, float* %260, align 4
  %262 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 74
  %263 = load float, float* %262, align 4
  %264 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 75
  %265 = load float, float* %264, align 4
  %266 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 76
  %267 = load float, float* %266, align 4
  %268 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 77
  %269 = load float, float* %268, align 4
  %270 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 78
  %271 = load float, float* %270, align 4
  %272 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 79
  %273 = load float, float* %272, align 4
  %274 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 80
  %275 = load float, float* %274, align 4
  %276 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 81
  %277 = load float, float* %276, align 4
  %278 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 82
  %279 = load float, float* %278, align 4
  %280 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 83
  %281 = load float, float* %280, align 4
  %282 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 84
  %283 = load float, float* %282, align 4
  %284 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 85
  %285 = load float, float* %284, align 4
  %286 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 86
  %287 = load float, float* %286, align 4
  %288 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 87
  %289 = load float, float* %288, align 4
  %290 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 88
  %291 = load float, float* %290, align 4
  %292 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 89
  %293 = load float, float* %292, align 4
  %294 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 90
  %295 = load float, float* %294, align 4
  %296 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 91
  %297 = load float, float* %296, align 4
  %298 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 92
  %299 = load float, float* %298, align 4
  %300 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 93
  %301 = load float, float* %300, align 4
  %302 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 94
  %303 = load float, float* %302, align 4
  %304 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 95
  %305 = load float, float* %304, align 4
  %306 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 96
  %307 = load float, float* %306, align 4
  %308 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 97
  %309 = load float, float* %308, align 4
  %310 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 98
  %311 = load float, float* %310, align 4
  %312 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 99
  %313 = load float, float* %312, align 4
  %314 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 0
  store float %115, float* %314, align 4
  %315 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 1
  store float %117, float* %315, align 4
  %316 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 2
  store float %119, float* %316, align 4
  %317 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 3
  store float %121, float* %317, align 4
  %318 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 4
  store float %123, float* %318, align 4
  %319 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 5
  store float %125, float* %319, align 4
  %320 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 6
  store float %127, float* %320, align 4
  %321 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 7
  store float %129, float* %321, align 4
  %322 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 8
  store float %131, float* %322, align 4
  %323 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 9
  store float %133, float* %323, align 4
  %324 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 10
  store float %135, float* %324, align 4
  %325 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 11
  store float %137, float* %325, align 4
  %326 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 12
  store float %139, float* %326, align 4
  %327 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 13
  store float %141, float* %327, align 4
  %328 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 14
  store float %143, float* %328, align 4
  %329 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 15
  store float %145, float* %329, align 4
  %330 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 16
  store float %147, float* %330, align 4
  %331 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 17
  store float %149, float* %331, align 4
  %332 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 18
  store float %151, float* %332, align 4
  %333 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 19
  store float %153, float* %333, align 4
  %334 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 20
  store float %155, float* %334, align 4
  %335 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 21
  store float %157, float* %335, align 4
  %336 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 22
  store float %159, float* %336, align 4
  %337 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 23
  store float %161, float* %337, align 4
  %338 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 24
  store float %163, float* %338, align 4
  %339 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 25
  store float %165, float* %339, align 4
  %340 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 26
  store float %167, float* %340, align 4
  %341 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 27
  store float %169, float* %341, align 4
  %342 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 28
  store float %171, float* %342, align 4
  %343 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 29
  store float %173, float* %343, align 4
  %344 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 30
  store float %175, float* %344, align 4
  %345 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 31
  store float %177, float* %345, align 4
  %346 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 32
  store float %179, float* %346, align 4
  %347 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 33
  store float %181, float* %347, align 4
  %348 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 34
  store float %183, float* %348, align 4
  %349 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 35
  store float %185, float* %349, align 4
  %350 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 36
  store float %187, float* %350, align 4
  %351 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 37
  store float %189, float* %351, align 4
  %352 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 38
  store float %191, float* %352, align 4
  %353 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 39
  store float %193, float* %353, align 4
  %354 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 40
  store float %195, float* %354, align 4
  %355 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 41
  store float %197, float* %355, align 4
  %356 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 42
  store float %199, float* %356, align 4
  %357 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 43
  store float %201, float* %357, align 4
  %358 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 44
  store float %203, float* %358, align 4
  %359 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 45
  store float %205, float* %359, align 4
  %360 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 46
  store float %207, float* %360, align 4
  %361 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 47
  store float %209, float* %361, align 4
  %362 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 48
  store float %211, float* %362, align 4
  %363 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 49
  store float %213, float* %363, align 4
  %364 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 50
  store float %215, float* %364, align 4
  %365 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 51
  store float %217, float* %365, align 4
  %366 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 52
  store float %219, float* %366, align 4
  %367 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 53
  store float %221, float* %367, align 4
  %368 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 54
  store float %223, float* %368, align 4
  %369 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 55
  store float %225, float* %369, align 4
  %370 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 56
  store float %227, float* %370, align 4
  %371 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 57
  store float %229, float* %371, align 4
  %372 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 58
  store float %231, float* %372, align 4
  %373 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 59
  store float %233, float* %373, align 4
  %374 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 60
  store float %235, float* %374, align 4
  %375 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 61
  store float %237, float* %375, align 4
  %376 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 62
  store float %239, float* %376, align 4
  %377 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 63
  store float %241, float* %377, align 4
  %378 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 64
  store float %243, float* %378, align 4
  %379 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 65
  store float %245, float* %379, align 4
  %380 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 66
  store float %247, float* %380, align 4
  %381 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 67
  store float %249, float* %381, align 4
  %382 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 68
  store float %251, float* %382, align 4
  %383 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 69
  store float %253, float* %383, align 4
  %384 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 70
  store float %255, float* %384, align 4
  %385 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 71
  store float %257, float* %385, align 4
  %386 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 72
  store float %259, float* %386, align 4
  %387 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 73
  store float %261, float* %387, align 4
  %388 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 74
  store float %263, float* %388, align 4
  %389 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 75
  store float %265, float* %389, align 4
  %390 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 76
  store float %267, float* %390, align 4
  %391 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 77
  store float %269, float* %391, align 4
  %392 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 78
  store float %271, float* %392, align 4
  %393 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 79
  store float %273, float* %393, align 4
  %394 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 80
  store float %275, float* %394, align 4
  %395 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 81
  store float %277, float* %395, align 4
  %396 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 82
  store float %279, float* %396, align 4
  %397 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 83
  store float %281, float* %397, align 4
  %398 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 84
  store float %283, float* %398, align 4
  %399 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 85
  store float %285, float* %399, align 4
  %400 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 86
  store float %287, float* %400, align 4
  %401 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 87
  store float %289, float* %401, align 4
  %402 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 88
  store float %291, float* %402, align 4
  %403 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 89
  store float %293, float* %403, align 4
  %404 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 90
  store float %295, float* %404, align 4
  %405 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 91
  store float %297, float* %405, align 4
  %406 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 92
  store float %299, float* %406, align 4
  %407 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 93
  store float %301, float* %407, align 4
  %408 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 94
  store float %303, float* %408, align 4
  %409 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 95
  store float %305, float* %409, align 4
  %410 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 96
  store float %307, float* %410, align 4
  %411 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 97
  store float %309, float* %411, align 4
  %412 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 98
  store float %311, float* %412, align 4
  %413 = getelementptr [100 x float], [100 x float]* %1, i32 0, i32 99
  store float %313, float* %413, align 4
  ret void
}


!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!14}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 4
!9 = i32 2
!10 = !{!9, !9, !0}
!11 = !{!8, !10}
!12 = void ()* @main
!13 = !"main"
!14 = !{!12, !13, null, null, !11}
=== texture and sampler handles passed on ===
; entry main (compute)
%struct.SamplerState = type { i32 }
%"class.Texture2D<vector<float, 4> >" = type { <4 x float> }
%"class.Texture2D<vector<int, 4> >" = type { <4 x i32> }
%dx.types.Handle = type { i8* }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 3, i32 0, i32 0, i1 false)
  %1 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 0, i32 1, i1 false)
  %2 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 0, i32 1, i32 2, i1 false)
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0

attributes #0 = { nounwind readonly }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!25}
!dx.entryPoints = !{!30}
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
!11 = !{!1, !9, !10, !1, !1, !0, !1, null}
!12 = %"class.Texture2D<vector<float, 4> >"* undef
!13 = !"t"
!14 = i32 9
!15 = !{!1, !14}
!16 = i32 2
!17 = !{!1, !12, !13, !1, !0, !0, !16, !1, !15}
!18 = %"class.Texture2D<vector<int, 4> >"* undef
!19 = !"ti"
!20 = i32 4
!21 = !{!1, !20}
!22 = !{!0, !18, !19, !1, !16, !0, !16, !1, !21}
!23 = !{!17, !22}
!24 = !{!11}
!25 = !{!23, null, null, !24}
!26 = !{!0, !0, !0}
!27 = !{!20, !26}
!28 = void ()* @main
!29 = !"main"
!30 = !{!28, !29, null, !25, !27}
=== interpolation, invariant and builtins of a vertex and a fragment shader ===
; entry vs (vertex)
%wgz.system = type { [2 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @vs() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.loadInput.i32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %2 = call i32 @dx.op.loadInput.i32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %3 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %0, i32 0)
  %4 = extractvalue %dx.types.CBufRet.i32 %3, 0
  %5 = add i32 %2, %4
  %6 = call i32 @dx.op.loadInput.i32(i32 4, i32 2, i32 0, i8 0, i32 undef)
  %7 = extractvalue %dx.types.CBufRet.i32 %3, 1
  %8 = add i32 %6, %7
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 1, i32 0, i8 0, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 2, i32 0, i8 0, float 0)
  call void @dx.op.storeOutput.i32(i32 5, i32 3, i32 0, i8 0, i32 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 4, i32 0, i8 0, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 4, i32 0, i8 1, float 0)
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
!dx.entryPoints = !{!50}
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
!17 = !"LOC"
!18 = i8 5
!19 = i8 0
!20 = !{!1}
!21 = i8 1
!22 = !{!1, !17, !18, !19, !20, !19, !0, !21, !1, !19, !16}
!23 = !"SV_VertexID"
!24 = !{!0, !23, !18, !21, !20, !19, !0, !21, !0, !19, !16}
!25 = i32 2
!26 = !"SV_InstanceID"
!27 = i8 2
!28 = !{!25, !26, !18, !27, !20, !19, !0, !21, !25, !19, !16}
!29 = !{!22, !24, !28}
!30 = i32 15
!31 = !{!15, !30}
!32 = !"SV_Position"
!33 = i8 9
!34 = i8 3
!35 = i8 4
!36 = !{!1, !32, !33, !34, !20, !35, !0, !35, !1, !19, !31}
!37 = !{!0, !17, !33, !19, !20, !18, !0, !21, !0, !19, !16}
!38 = !{!0}
!39 = i8 6
!40 = !{!25, !17, !33, !19, !38, !39, !0, !21, !25, !19, !16}
!41 = !{!25}
!42 = !{!15, !17, !18, !19, !41, !21, !0, !21, !15, !19, !16}
!43 = !{!15, !15}
!44 = i32 4
!45 = !{!15}
!46 = !{!44, !17, !33, !19, !45, !27, !0, !27, !44, !19, !43}
!47 = !{!36, !37, !40, !42, !46}
!48 = !{!29, !47, null}
!49 = void ()* @vs
!50 = !{!49, !5, !48, !14, null}
; entry fs (fragment)
define void @fs() {
bb0:
  %0 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 0, i32 undef)
  %1 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 1, i32 undef)
  %2 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 2, i32 undef)
  %3 = call float @dx.op.loadInput.f32(i32 4, i32 0, i32 0, i8 3, i32 undef)
  %4 = fdiv float 1, %3
  %5 = call float @dx.op.loadInput.f32(i32 4, i32 1, i32 0, i8 0, i32 undef)
  %6 = call float @dx.op.loadInput.f32(i32 4, i32 2, i32 0, i8 0, i32 undef)
  %7 = call i32 @dx.op.loadInput.i32(i32 4, i32 3, i32 0, i8 0, i32 undef)
  %8 = call float @dx.op.loadInput.f32(i32 4, i32 4, i32 0, i8 0, i32 undef)
  %9 = call float @dx.op.loadInput.f32(i32 4, i32 4, i32 0, i8 1, i32 undef)
  %10 = call i32 @dx.op.loadInput.i32(i32 4, i32 5, i32 0, i8 0, i32 undef)
  %11 = icmp ne i32 %10, 0
  %12 = call i32 @dx.op.sampleIndex.i32(i32 90)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 1, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 2, float 0)
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 3, float 0)
  ret void
}

declare float @dx.op.loadInput.f32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.loadInput.i32(i32, i32, i32, i8, i32) #0
declare i32 @dx.op.sampleIndex.i32(i32) #0
declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #1

attributes #0 = { nounwind readnone }
attributes #1 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!52}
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
!18 = !{!8, !0}
!19 = !"LOC"
!20 = i8 5
!21 = i8 1
!22 = !{!0, !19, !12, !16, !14, !20, !0, !21, !0, !16, !18}
!23 = i32 2
!24 = !{!0}
!25 = i8 6
!26 = !{!23, !19, !12, !16, !24, !25, !0, !21, !23, !16, !18}
!27 = !{!23}
!28 = !{!8, !19, !20, !16, !27, !21, !0, !21, !8, !16, !18}
!29 = !{!8, !8}
!30 = i32 4
!31 = !{!8}
!32 = i8 2
!33 = !{!30, !19, !12, !16, !31, !32, !0, !32, !30, !16, !29}
!34 = i32 5
!35 = !"SV_IsFrontFace"
!36 = i8 13
!37 = i32 17
!38 = !{!34, !35, !20, !36, !14, !21, !0, !21, !37, !16, !18}
!39 = !"SV_SampleIndex"
!40 = i8 12
!41 = i32 -1
!42 = i8 -1
!43 = !{!6, !39, !20, !40, !14, !21, !0, !21, !41, !42, null}
!44 = !{!17, !22, !26, !28, !33, !38, !43}
!45 = !"SV_Target"
!46 = i8 16
!47 = !{!1, !45, !12, !46, !14, !16, !0, !15, !1, !16, !10}
!48 = !{!47}
!49 = !{!44, !48, null}
!50 = void ()* @fs
!51 = !"fs"
!52 = !{!50, !51, !49, null, null}
=== frag_depth and compute builtins ===
; entry fs (fragment)
define void @fs() {
bb0:
  call void @dx.op.storeOutput.f32(i32 5, i32 0, i32 0, i8 0, float 0.5)
  ret void
}

declare void @dx.op.storeOutput.f32(i32, i32, i32, i8, float) #0

attributes #0 = { nounwind }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!23}
!0 = i32 1
!1 = i32 0
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"ps"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 3
!9 = !{!8, !0}
!10 = !"SV_Depth"
!11 = i8 9
!12 = i8 17
!13 = !{!1}
!14 = i8 0
!15 = i8 1
!16 = i32 -1
!17 = i8 -1
!18 = !{!1, !10, !11, !12, !13, !14, !0, !15, !16, !17, !9}
!19 = !{!18}
!20 = !{null, !19, null}
!21 = void ()* @fs
!22 = !"fs"
!23 = !{!21, !22, !20, null, null}
; entry main (compute)
%wgz.system = type { [3 x i32] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.i32 = type { i32, i32, i32, i32 }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.threadIdInGroup.i32(i32 95, i32 0)
  %2 = call i32 @dx.op.threadIdInGroup.i32(i32 95, i32 1)
  %3 = call i32 @dx.op.threadIdInGroup.i32(i32 95, i32 2)
  %4 = call i32 @dx.op.threadId.i32(i32 93, i32 0)
  %5 = call i32 @dx.op.threadId.i32(i32 93, i32 1)
  %6 = call i32 @dx.op.threadId.i32(i32 93, i32 2)
  %7 = call i32 @dx.op.groupId.i32(i32 94, i32 0)
  %8 = call i32 @dx.op.groupId.i32(i32 94, i32 1)
  %9 = call i32 @dx.op.groupId.i32(i32 94, i32 2)
  %10 = call %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32 59, %dx.types.Handle %0, i32 0)
  %11 = extractvalue %dx.types.CBufRet.i32 %10, 0
  %12 = extractvalue %dx.types.CBufRet.i32 %10, 1
  %13 = extractvalue %dx.types.CBufRet.i32 %10, 2
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.threadIdInGroup.i32(i32, i32) #1
declare i32 @dx.op.threadId.i32(i32, i32) #1
declare i32 @dx.op.groupId.i32(i32, i32) #1
declare %dx.types.CBufRet.i32 @dx.op.cbufferLoadLegacy.i32(i32, %dx.types.Handle, i32) #0

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!15}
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
!9 = %wgz.system* undef
!10 = !"wgz.system"
!11 = i32 8
!12 = i32 12
!13 = !{!1, !9, !10, !11, !1, !0, !12, null}
!14 = !{!13}
!15 = !{null, null, !14, null}
!16 = i32 4
!17 = i32 2
!18 = !{!16, !17, !0}
!19 = !{!16, !18}
!20 = void ()* @main
!21 = !"main"
!22 = !{!20, !21, null, !15, !19}
=== spills of array and matrix values, one loaded from a buffer ===
; entry main (compute)
%cbuffer.u = type { [2 x <4 x i32>] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.f32 = type { float, float, float, float }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = call i32 @dx.op.flattenedThreadIdInGroup.i32(i32 96)
  %2 = call i32 @dx.op.binary.i32(i32 40, i32 %1, i32 2)
  %3 = icmp eq i32 %2, 1
  %4 = icmp eq i32 %2, 0
  %5 = call i32 @dx.op.binary.i32(i32 40, i32 %1, i32 1)
  %6 = icmp eq i32 %5, 0
  %7 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)
  %8 = extractvalue %dx.types.CBufRet.f32 %7, 0
  %9 = extractvalue %dx.types.CBufRet.f32 %7, 1
  %10 = extractvalue %dx.types.CBufRet.f32 %7, 2
  %11 = extractvalue %dx.types.CBufRet.f32 %7, 3
  %12 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 1)
  %13 = extractvalue %dx.types.CBufRet.f32 %12, 0
  %14 = extractvalue %dx.types.CBufRet.f32 %12, 1
  %15 = extractvalue %dx.types.CBufRet.f32 %12, 2
  %16 = extractvalue %dx.types.CBufRet.f32 %12, 3
  %17 = call i32 @dx.op.binary.i32(i32 40, i32 %1, i32 1)
  %18 = icmp eq i32 %17, 0
  %19 = select i1 %18, float %8, float %13
  %20 = select i1 %18, float %9, float %14
  %21 = select i1 %18, float %10, float %15
  %22 = select i1 %18, float %11, float %16
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare i32 @dx.op.flattenedThreadIdInGroup.i32(i32) #1
declare i32 @dx.op.binary.i32(i32, i32, i32) #1
declare %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32, %dx.types.Handle, i32) #0

attributes #0 = { nounwind readonly }
attributes #1 = { nounwind readnone }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.resources = !{!14}
!dx.entryPoints = !{!20}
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
!11 = i32 32
!12 = !{!1, !9, !10, !1, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 4
!16 = !{!0, !0, !0}
!17 = !{!15, !16}
!18 = void ()* @main
!19 = !"main"
!20 = !{!18, !19, null, !14, !17}
