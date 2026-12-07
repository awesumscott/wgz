; entry main (compute)
define void @main() {
bb0:
  %0 = icmp sgt i32 0, 0
  br i1 %0, label bb1, label bb2
bb1:
  br label bb6
bb2:
  %1 = icmp slt i32 0, 0
  br i1 %1, label bb3, label bb4
bb3:
  br label bb6
bb4:
  br label bb5
bb5:
  br label bb6
bb6:
  %2 = phi i32 [ 1, bb1 ], [ -1, bb3 ], [ 0, bb5 ]
  %3 = fcmp ogt float 0, 0
  br i1 %3, label bb7, label bb8
bb7:
  %4 = fcmp ogt float 0, 0
  br label bb8
bb8:
  %5 = phi i1 [ %3, bb6 ], [ %4, bb7 ]
  br i1 %5, label bb9, label bb10
bb9:
  br label bb19
bb10:
  %6 = fcmp olt float 0, 0
  %7 = xor i1 %6, true
  br i1 %7, label bb11, label bb12
bb11:
  %8 = fcmp olt float 0, 0
  br label bb12
bb12:
  %9 = phi i1 [ %6, bb10 ], [ %8, bb11 ]
  br i1 %9, label bb13, label bb18
bb13:
  %10 = fcmp olt float 0, 0
  br i1 %10, label bb14, label bb15
bb14:
  %11 = fcmp olt float 0, 0
  br label bb15
bb15:
  %12 = phi i1 [ %10, bb13 ], [ %11, bb14 ]
  br i1 %12, label bb16, label bb17
bb16:
  br label bb17
bb17:
  %13 = phi i32 [ 2, bb15 ], [ 3, bb16 ]
  br label bb18
bb18:
  %14 = phi i32 [ 0, bb12 ], [ %13, bb17 ]
  br label bb19
bb19:
  %15 = phi i32 [ 1, bb9 ], [ %14, bb18 ]
  br label bb20
bb20:
  %16 = phi i32 [ 0, bb19 ], [ %21, bb25 ]
  %17 = icmp ult i32 %16, 0
  %18 = xor i1 %17, true
  br i1 %18, label bb21, label bb22
bb21:
  br label bb26
bb22:
  %19 = mul i32 %16, %16
  %20 = icmp eq i32 %19, 0
  br i1 %20, label bb23, label bb24
bb23:
  br label bb27
bb24:
  br label bb25
bb25:
  %21 = add i32 %16, 1
  br label bb20
bb26:
  br label bb27
bb27:
  %22 = phi i32 [ %16, bb23 ], [ -1, bb26 ]
  br label bb28
bb28:
  %23 = phi i32 [ 0, bb27 ], [ %33, bb35 ]
  %24 = phi i32 [ 0, bb27 ], [ %32, bb35 ]
  %25 = icmp ult i32 %23, 0
  %26 = xor i1 %25, true
  br i1 %26, label bb29, label bb30
bb29:
  br label bb36
bb30:
  %27 = urem i32 %23, 2
  %28 = icmp eq i32 %27, 0
  br i1 %28, label bb31, label bb32
bb31:
  br label bb35
bb32:
  %29 = add i32 %24, %23
  %30 = icmp ugt i32 %29, 0
  br i1 %30, label bb33, label bb34
bb33:
  br label bb36
bb34:
  %31 = add i32 %24, %23
  br label bb35
bb35:
  %32 = phi i32 [ %24, bb31 ], [ %31, bb34 ]
  %33 = add i32 %23, 1
  br label bb28
bb36:
  br label bb37
bb37:
  %34 = phi i32 [ 1, bb36 ], [ %43, bb47 ]
  %35 = icmp ult i32 %34, 0
  %36 = xor i1 %35, true
  br i1 %36, label bb38, label bb39
bb38:
  br label bb48
bb39:
  br label bb40
bb40:
  %37 = phi i32 [ %34, bb39 ], [ %42, bb45 ]
  %38 = icmp ult i32 %37, 0
  %39 = xor i1 %38, true
  br i1 %39, label bb41, label bb42
bb41:
  br label bb46
bb42:
  %40 = mul i32 %34, %37
  %41 = icmp eq i32 %40, 0
  br i1 %41, label bb43, label bb44
bb43:
  br label bb49
bb44:
  br label bb45
bb45:
  %42 = add i32 %37, 1
  br label bb40
bb46:
  br label bb47
bb47:
  %43 = add i32 %34, 1
  br label bb37
bb48:
  br label bb49
bb49:
  %44 = phi i32 [ %34, bb43 ], [ 0, bb48 ]
  %45 = phi i32 [ %37, bb43 ], [ 0, bb48 ]
  br label bb50
bb50:
  %46 = phi i32 [ 0, bb49 ], [ %57, bb55 ]
  %47 = phi i32 [ 0, bb49 ], [ %50, bb55 ]
  %48 = icmp ult i32 %46, 0
  %49 = xor i1 %48, true
  br i1 %49, label bb51, label bb52
bb51:
  br label bb56
bb52:
  %50 = add i32 %47, 1
  br label bb53
bb53:
  %51 = add i32 %46, 1
  %52 = add i32 %46, 3
  %53 = icmp ugt i32 %46, 2
  br i1 %53, label bb54, label bb55
bb54:
  %54 = urem i32 %46, 2
  %55 = icmp eq i32 %54, 1
  br label bb55
bb55:
  %56 = phi i1 [ %53, bb53 ], [ %55, bb54 ]
  %57 = select i1 %56, i32 %52, i32 %51
  br label bb50
bb56:
  br label bb57
bb57:
  %58 = phi i32 [ 0, bb56 ], [ %66, bb62 ]
  %59 = and i32 %58, 31
  %60 = lshr i32 0, %59
  %61 = and i32 %60, 1
  %62 = icmp eq i32 %61, 1
  %63 = xor i1 %62, true
  br i1 %63, label bb58, label bb59
bb58:
  %64 = icmp eq i32 %58, 31
  br label bb59
bb59:
  %65 = phi i1 [ %62, bb57 ], [ %64, bb58 ]
  br i1 %65, label bb60, label bb61
bb60:
  br label bb63
bb61:
  br label bb62
bb62:
  %66 = add i32 %58, 1
  br label bb57
bb63:
  br label bb64
bb64:
  %67 = phi float [ 0, bb63 ], [ %71, bb67 ]
  %68 = phi i32 [ 0, bb63 ], [ %72, bb67 ]
  %69 = fcmp ogt float %67, 1
  %70 = xor i1 %69, true
  br i1 %70, label bb65, label bb66
bb65:
  br label bb68
bb66:
  %71 = fmul float %67, 0.5
  br label bb67
bb67:
  %72 = add i32 %68, 1
  br label bb64
bb68:
  ret void
}


!dx.version = !{!2}
!dx.valver = !{!4}
!dx.shaderModel = !{!7}
!dx.entryPoints = !{!13}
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
!11 = void ()* @main
!12 = !"main"
!13 = !{!11, !12, null, null, !10}
