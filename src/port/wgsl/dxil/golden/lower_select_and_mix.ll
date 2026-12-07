; entry main (compute)
define void @main() {
bb0:
  %0 = fsub float 1, 0
  %1 = fmul float 0, %0
  %2 = fmul float 0, 0
  %3 = fadd float %1, %2
  %4 = fsub float 1, 0
  %5 = fmul float 0, %4
  %6 = fmul float 0, 0
  %7 = fadd float %5, %6
  %8 = fsub float 1, 0
  %9 = fmul float 0, %8
  %10 = fmul float 0, 0
  %11 = fadd float %9, %10
  %12 = fmul float 0, 0
  %13 = fmul float 0, 0
  %14 = fdiv float 0, 0
  %15 = fdiv float 0, 0
  %16 = fsub float %12, %14
  %17 = fsub float %13, %15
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
