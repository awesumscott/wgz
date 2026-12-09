; entry main (compute)
define void @main() {
bb0:
  %0 = icmp eq i64 0, 0
  %1 = icmp eq i64 0, -1
  %2 = icmp eq i64 0, -9223372036854775808
  %3 = and i1 %1, %2
  %4 = or i1 %0, %3
  %5 = select i1 %4, i64 1, i64 0
  %6 = sdiv i64 0, %5
  %7 = icmp eq i64 0, 0
  %8 = icmp eq i64 0, -1
  %9 = icmp eq i64 0, -9223372036854775808
  %10 = and i1 %8, %9
  %11 = or i1 %7, %10
  %12 = select i1 %11, i64 1, i64 0
  %13 = srem i64 0, %12
  %14 = add i64 %6, %13
  %15 = icmp eq i64 0, 0
  %16 = select i1 %15, i64 1, i64 0
  %17 = udiv i64 0, %16
  %18 = add i64 %14, %17
  %19 = icmp eq i64 0, 0
  %20 = select i1 %19, i64 1, i64 0
  %21 = urem i64 0, %20
  %22 = add i64 %18, %21
  %23 = and i32 0, 63
  %24 = zext i32 %23 to i64
  %25 = shl i64 0, %24
  %26 = and i32 0, 63
  %27 = zext i32 %26 to i64
  %28 = lshr i64 0, %27
  %29 = xor i64 %25, %28
  %30 = zext i32 3 to i64
  %31 = shl i64 0, %30
  %32 = xor i64 %29, %31
  %33 = fcmp oeq float 0, 0
  %34 = call float @dx.op.binary.f32(i32 35, float 0, float -9223372000000000000)
  %35 = call float @dx.op.binary.f32(i32 36, float %34, float 9223371500000000000)
  %36 = fptosi float %35 to i64
  %37 = fcmp oge float 0, 9223372000000000000
  %38 = select i1 %37, i64 9223372036854775807, i64 %36
  %39 = fcmp oeq float 0, 0
  %40 = call float @dx.op.binary.f32(i32 35, float 0, float 0)
  %41 = call float @dx.op.binary.f32(i32 36, float %40, float 18446743000000000000)
  %42 = fptoui float %41 to i64
  %43 = fcmp oge float 0, 18446744000000000000
  %44 = select i1 %43, i64 -1, i64 %42
  %45 = fcmp oeq float 0, 0
  %46 = fcmp oeq float 0, 0
  %47 = call float @dx.op.binary.f32(i32 35, float 0, float -9223372000000000000)
  %48 = call float @dx.op.binary.f32(i32 36, float %47, float 9223371500000000000)
  %49 = call float @dx.op.binary.f32(i32 35, float 0, float -9223372000000000000)
  %50 = call float @dx.op.binary.f32(i32 36, float %49, float 9223371500000000000)
  %51 = fptosi float %48 to i64
  %52 = fptosi float %50 to i64
  %53 = fcmp oge float 0, 9223372000000000000
  %54 = fcmp oge float 0, 9223372000000000000
  %55 = select i1 %53, i64 9223372036854775807, i64 %51
  %56 = select i1 %54, i64 9223372036854775807, i64 %52
  %57 = add i64 %38, %55
  %58 = add i64 %44, %56
  %59 = sext i32 0 to i64
  %60 = zext i32 0 to i64
  %61 = trunc i64 0 to i32
  %62 = sext i32 %61 to i64
  %63 = trunc i64 0 to i32
  %64 = zext i32 %63 to i64
  %65 = add i64 %59, %62
  %66 = add i64 %60, %64
  %67 = add i64 0, 0
  %68 = add i64 0, 0
  br label bb1
bb1:
  %69 = phi i64 [ 1, bb0 ], [ %74, bb4 ]
  %70 = phi i64 [ 0, bb0 ], [ %73, bb4 ]
  %71 = icmp slt i64 %69, 5
  %72 = xor i1 %71, true
  br i1 %72, label bb2, label bb3
bb2:
  br label bb5
bb3:
  %73 = add i64 %70, %69
  br label bb4
bb4:
  %74 = add i64 %69, 1
  br label bb1
bb5:
  %75 = add i64 %70, 0
  ret void
}

declare float @dx.op.binary.f32(i32, float, float) #0

attributes #0 = { nounwind readnone }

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
!8 = i64 1048576
!9 = i32 4
!10 = !{!0, !0, !0}
!11 = !{!1, !8, !9, !10}
!12 = void ()* @main
!13 = !"main"
!14 = !{!12, !13, null, null, !11}
