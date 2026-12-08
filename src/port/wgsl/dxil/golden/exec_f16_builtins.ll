; entry main (compute)
define void @main() {
bb0:
  %0 = call half @dx.op.unary.f16(i32 6, half 0)
  %1 = call half @dx.op.unary.f16(i32 22, half 0)
  %2 = call half @dx.op.unary.f16(i32 26, half 0)
  %3 = call half @dx.op.unary.f16(i32 27, half 0)
  %4 = call half @dx.op.unary.f16(i32 24, half 0)
  %5 = call half @dx.op.unary.f16(i32 25, half 0)
  %6 = fmul half 0, 1.442
  %7 = call half @dx.op.unary.f16(i32 21, half %6)
  %8 = call half @dx.op.unary.f16(i32 23, half 0)
  %9 = fmul half %8, 0.6934
  %10 = call half @dx.op.unary.f16(i32 13, half 0)
  %11 = call half @dx.op.unary.f16(i32 12, half 0)
  %12 = call half @dx.op.unary.f16(i32 18, half 0)
  %13 = call half @dx.op.unary.f16(i32 23, half 0)
  %14 = fmul half 0, %13
  %15 = call half @dx.op.unary.f16(i32 21, half %14)
  %16 = fdiv half 0, 0
  %17 = call half @dx.op.unary.f16(i32 17, half %16)
  %18 = fcmp olt half 0, 0
  %19 = fcmp oeq half 0, 0
  %20 = fcmp oge half 0, 0
  %21 = fcmp olt half 0, 0
  %22 = and i1 %18, %20
  %23 = fadd half %17, 3.14
  %24 = select i1 %22, half %23, half %17
  %25 = and i1 %18, %21
  %26 = fsub half %17, 3.14
  %27 = select i1 %25, half %26, half %24
  %28 = and i1 %19, %21
  %29 = select i1 %28, half -1.57, half %27
  %30 = and i1 %19, %20
  %31 = select i1 %30, half 1.57, half %29
  %32 = call half @dx.op.binary.f16(i32 35, half 0, half 0)
  %33 = call half @dx.op.binary.f16(i32 36, half %32, half 1)
  %34 = call half @dx.op.binary.f16(i32 36, half 0, half 0)
  %35 = call half @dx.op.binary.f16(i32 35, half 0, half 0)
  %36 = call half @dx.op.binary.f16(i32 36, half %35, half 0)
  %37 = call half @dx.op.binary.f16(i32 35, half 0, half 0)
  %38 = call half @dx.op.binary.f16(i32 35, half %37, half 0)
  %39 = fcmp ole half 0.5, 0
  %40 = select i1 %39, half 1, half 0
  %41 = fcmp ole half 0, 0.5
  %42 = select i1 %41, half 1, half 0
  %43 = fsub half 0, 0
  %44 = fsub half 1, 0
  %45 = fdiv half %43, %44
  %46 = call half @dx.op.unary.f16(i32 7, half %45)
  %47 = fmul half 2, %46
  %48 = fsub half 3, %47
  %49 = fmul half %46, %46
  %50 = fmul half %49, %48
  %51 = fsub half 1, 0
  %52 = fmul half 1, %51
  %53 = fmul half 3, 0
  %54 = fadd half %52, %53
  %55 = call half @dx.op.dot3.f16(i32 55, half 0, half 0, half 0, half 0, half 0, half 0)
  %56 = call half @dx.op.unary.f16(i32 25, half %55)
  %57 = fmul half 0, %56
  %58 = fmul half 0, %56
  %59 = fmul half 0, %56
  %60 = call half @dx.op.dot3.f16(i32 55, half 0, half 0, half 0, half 0, half 0, half 0)
  %61 = call half @dx.op.unary.f16(i32 24, half %60)
  %62 = call half @dx.op.dot3.f16(i32 55, half 0, half 0, half 0, half 0, half 0, half 0)
  %63 = call half @dx.op.unary.f16(i32 24, half %62)
  %64 = fsub half %63, 1
  %65 = fmul half 0, 0
  %66 = fmul half 0, 0
  %67 = fsub half %65, %66
  %68 = fmul half 0, 0
  %69 = fmul half 0, 0
  %70 = fsub half %68, %69
  %71 = fmul half 0, 0
  %72 = fmul half 0, 0
  %73 = fsub half %71, %72
  %74 = call half @dx.op.dot2.f16(i32 54, half 0, half 0, half 0, half 0)
  %75 = fmul half 2, %74
  %76 = fmul half %75, 0
  %77 = fsub half 0, %76
  %78 = fmul half %75, 0
  %79 = fsub half 0, %78
  %80 = call half @dx.op.dot3.f16(i32 55, half 0, half 0, half 0, half 0, half 0, half 0)
  ret void
}

declare half @dx.op.unary.f16(i32, half) #0
declare half @dx.op.binary.f16(i32, half, half) #0
declare half @dx.op.dot3.f16(i32, half, half, half, half, half, half) #0
declare half @dx.op.dot2.f16(i32, half, half, half, half) #0

attributes #0 = { nounwind readnone }

!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!15}
!0 = i32 1
!1 = i32 2
!2 = !{!0, !1}
!3 = i32 10
!4 = !{!0, !3}
!5 = !"cs"
!6 = i32 6
!7 = !{!5, !6, !1}
!8 = i32 0
!9 = i64 8388640
!10 = i32 4
!11 = !{!0, !0, !0}
!12 = !{!8, !9, !10, !11}
!13 = void ()* @main
!14 = !"main"
!15 = !{!13, !14, null, null, !12}
