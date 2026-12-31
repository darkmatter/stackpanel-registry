# AWS EC2 Instance custom provider for Alchemy v2.
#
# Scaffolds a standalone Effect v4 `Ec2Instance` resource + `Ec2InstanceProvider`
# (using `@distilled.cloud/aws/ec2`) with snapshot-based in-place updates and
# adoption. Depends on the `aws` provider Layer (`Layer.provideMerge(AWS.providers())`).
{ lib, ... }:
{
  config.stackpanel.alchemy.providers.aws-ec2 = lib.mapAttrs (_: lib.mkDefault) {
    package = null;
    localModule = "providers/ec2-instance.ts";
    namespace = "AwsEc2";
    providersExpr = "AwsEc2.Ec2InstanceProvider()";
    stateExpr = null;
    dependsOn = [ "aws" ];
    requiredPackages = [ "@distilled.cloud/aws" ];
    files = {
      "providers/ec2-instance.ts" = ./ts/ec2-instance.ts;
      "providers/ec2-lifecycle.ts" = ./ts/ec2-lifecycle.ts;
    };
    deployEnvs = { };
  };
}
