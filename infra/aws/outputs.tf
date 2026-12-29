output "public_ip" {
  value = aws_eip.app.public_ip
}

output "dashboard_url" {
  value = "http://${aws_eip.app.public_ip}:8501"
}

output "api_docs_url" {
  value = "http://${aws_eip.app.public_ip}:8000/docs"
}

output "ssh_command" {
  value = "ssh -i ${path.module}/keys/${var.project_name}.pem ec2-user@${aws_eip.app.public_ip}"
}

output "key_path" {
  value = abspath("${path.module}/keys/${var.project_name}.pem")
}
