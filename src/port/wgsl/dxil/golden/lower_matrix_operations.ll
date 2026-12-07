; entry main (compute)
%cbuffer.u = type { [1 x <4 x i32>] }
%dx.types.Handle = type { i8* }
%dx.types.CBufRet.f32 = type { float, float, float, float }

define void @main() {
bb0:
  %0 = call %dx.types.Handle @dx.op.createHandle(i32 57, i8 2, i32 0, i32 0, i1 false)
  %1 = fadd float 0, 0
  %2 = fadd float 0, 0
  %3 = fadd float 0, 0
  %4 = fadd float 0, 0
  %5 = fsub float 0, 0
  %6 = fsub float 0, 0
  %7 = fsub float 0, 0
  %8 = fsub float 0, 0
  %9 = fmul float 0, 0
  %10 = fmul float 0, 0
  %11 = fadd float %9, %10
  %12 = fmul float 0, 0
  %13 = fmul float 0, 0
  %14 = fadd float %12, %13
  %15 = fmul float 0, 0
  %16 = fmul float 0, 0
  %17 = fadd float %15, %16
  %18 = fmul float 0, 0
  %19 = fmul float 0, 0
  %20 = fadd float %18, %19
  %21 = fmul float 0, 0
  %22 = fmul float 0, 0
  %23 = fadd float %21, %22
  %24 = fmul float 0, 0
  %25 = fmul float 0, 0
  %26 = fadd float %24, %25
  %27 = fmul float 0, 0
  %28 = fmul float 0, 0
  %29 = fadd float %27, %28
  %30 = fmul float 0, 0
  %31 = fmul float 0, 0
  %32 = fadd float %30, %31
  %33 = fmul float 0, 2
  %34 = fmul float 0, 2
  %35 = fmul float 0, 2
  %36 = fmul float 0, 2
  %37 = fmul float 5, 10
  %38 = fadd float %37, 4
  %39 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 0)
  %40 = extractvalue %dx.types.CBufRet.f32 %39, 0
  %41 = extractvalue %dx.types.CBufRet.f32 %39, 1
  %42 = extractvalue %dx.types.CBufRet.f32 %39, 2
  %43 = extractvalue %dx.types.CBufRet.f32 %39, 3
  %44 = call i32 @dx.op.binary.i32(i32 40, i32 0, i32 1)
  %45 = icmp eq i32 %44, 0
  %46 = select i1 %45, float %40, float %42
  %47 = select i1 %45, float %41, float %43
  %48 = mul i32 0, 8
  %49 = lshr i32 %48, 4
  %50 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 %49)
  %51 = extractvalue %dx.types.CBufRet.f32 %50, 0
  %52 = extractvalue %dx.types.CBufRet.f32 %50, 1
  %53 = extractvalue %dx.types.CBufRet.f32 %50, 2
  %54 = extractvalue %dx.types.CBufRet.f32 %50, 3
  %55 = lshr i32 %48, 2
  %56 = and i32 %55, 3
  %57 = icmp eq i32 %56, 2
  %58 = select i1 %57, float %53, float %54
  %59 = icmp eq i32 %56, 1
  %60 = select i1 %59, float %52, float %58
  %61 = icmp eq i32 %56, 0
  %62 = select i1 %61, float %51, float %60
  %63 = add i32 %48, 4
  %64 = lshr i32 %63, 4
  %65 = call %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32 59, %dx.types.Handle %0, i32 %64)
  %66 = extractvalue %dx.types.CBufRet.f32 %65, 0
  %67 = extractvalue %dx.types.CBufRet.f32 %65, 1
  %68 = extractvalue %dx.types.CBufRet.f32 %65, 2
  %69 = extractvalue %dx.types.CBufRet.f32 %65, 3
  %70 = lshr i32 %63, 2
  %71 = and i32 %70, 3
  %72 = icmp eq i32 %71, 2
  %73 = select i1 %72, float %68, float %69
  %74 = icmp eq i32 %71, 1
  %75 = select i1 %74, float %67, float %73
  %76 = icmp eq i32 %71, 0
  %77 = select i1 %76, float %66, float %75
  ret void
}

declare %dx.types.Handle @dx.op.createHandle(i32, i8, i32, i32, i1) #0
declare %dx.types.CBufRet.f32 @dx.op.cbufferLoadLegacy.f32(i32, %dx.types.Handle, i32) #0
declare i32 @dx.op.binary.i32(i32, i32, i32) #1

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
!11 = i32 16
!12 = !{!1, !9, !10, !1, !1, !0, !11, null}
!13 = !{!12}
!14 = !{null, null, !13, null}
!15 = i32 4
!16 = !{!0, !0, !0}
!17 = !{!15, !16}
!18 = void ()* @main
!19 = !"main"
!20 = !{!18, !19, null, !14, !17}
