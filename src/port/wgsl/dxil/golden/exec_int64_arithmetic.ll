; entry main (compute)
define void @main() {
bb0:
  %0 = add i64 0, 0
  %1 = sub i64 0, 0
  %2 = mul i64 0, 0
  %3 = mul i64 0, 0
  %4 = icmp eq i64 0, 0
  %5 = icmp eq i64 0, -1
  %6 = icmp eq i64 0, -9223372036854775808
  %7 = and i1 %5, %6
  %8 = or i1 %4, %7
  %9 = select i1 %8, i64 1, i64 0
  %10 = sdiv i64 0, %9
  %11 = icmp eq i64 0, 0
  %12 = icmp eq i64 0, -1
  %13 = icmp eq i64 0, -9223372036854775808
  %14 = and i1 %12, %13
  %15 = or i1 %11, %14
  %16 = select i1 %15, i64 1, i64 0
  %17 = srem i64 0, %16
  %18 = icmp eq i64 0, 0
  %19 = select i1 %18, i64 1, i64 0
  %20 = udiv i64 0, %19
  %21 = icmp eq i64 0, 0
  %22 = select i1 %21, i64 1, i64 0
  %23 = urem i64 0, %22
  %24 = and i64 0, 0
  %25 = or i64 0, 0
  %26 = xor i64 0, 0
  %27 = and i32 0, 63
  %28 = zext i32 %27 to i64
  %29 = shl i64 0, %28
  %30 = and i32 0, 63
  %31 = zext i32 %30 to i64
  %32 = ashr i64 0, %31
  %33 = and i32 0, 63
  %34 = zext i32 %33 to i64
  %35 = shl i64 0, %34
  %36 = and i32 0, 63
  %37 = zext i32 %36 to i64
  %38 = lshr i64 0, %37
  %39 = and i32 0, 63
  %40 = and i32 0, 63
  %41 = zext i32 %39 to i64
  %42 = ashr i64 0, %41
  %43 = zext i32 %40 to i64
  %44 = ashr i64 0, %43
  %45 = and i32 0, 63
  %46 = and i32 0, 63
  %47 = zext i32 %45 to i64
  %48 = shl i64 0, %47
  %49 = zext i32 %46 to i64
  %50 = shl i64 0, %49
  %51 = sub i64 0, 0
  %52 = xor i64 0, -1
  %53 = xor i64 0, -1
  %54 = sub i64 0, 0
  %55 = sub i64 0, 0
  %56 = icmp slt i64 0, 0
  %57 = icmp ult i64 0, 0
  %58 = icmp uge i64 0, 0
  %59 = icmp sgt i64 0, 0
  %60 = icmp eq i64 0, 0
  %61 = icmp ne i64 0, 0
  %62 = add i64 0, 0
  %63 = add i64 0, 0
  %64 = add i64 0, 0
  %65 = mul i64 0, 0
  %66 = mul i64 0, 0
  br label bb1
bb1:
  %67 = phi i64 [ 1, bb0 ], [ %72, bb4 ]
  %68 = phi i64 [ 0, bb0 ], [ %71, bb4 ]
  %69 = icmp ule i64 %67, 0
  %70 = xor i1 %69, true
  br i1 %70, label bb2, label bb3
bb2:
  br label bb5
bb3:
  %71 = add i64 %68, %67
  br label bb4
bb4:
  %72 = add i64 %67, 1
  br label bb1
bb5:
  br label bb6
bb6:
  %73 = phi i32 [ 0, bb5 ], [ %81, bb9 ]
  %74 = phi i64 [ 0, bb5 ], [ %79, bb9 ]
  %75 = phi i64 [ 0, bb5 ], [ %80, bb9 ]
  %76 = icmp slt i32 %73, 4
  %77 = xor i1 %76, true
  br i1 %77, label bb7, label bb8
bb7:
  br label bb10
bb8:
  %78 = call i64 @dx.op.binary.i64(i32 38, i64 %74, i64 1250000000)
  %79 = sub i64 %74, %78
  %80 = add i64 %75, %78
  br label bb9
bb9:
  %81 = add i32 %73, 1
  br label bb6
bb10:
  %82 = add i64 %75, %74
  %83 = mul i64 0, 2
  %84 = udiv i64 %83, 2
  %85 = add i64 0, %84
  %86 = add i64 %85, %83
  ret void
}

declare i64 @dx.op.binary.i64(i32, i64, i64) #0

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
