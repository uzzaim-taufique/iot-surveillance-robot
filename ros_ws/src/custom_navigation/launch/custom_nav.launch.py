"""Planner and MPC controller with the fixed-person exclusion used by the demo.

    ros2 launch custom_navigation custom_nav.launch.py
    ros2 launch custom_navigation custom_nav.launch.py person_x:=3.0 person_y:=-1.0

The controller starts disabled (enabled:=false). Enable it only when a patrol
or goal is ready:  ros2 param set /tb3_mpc_controller enabled true
The Flutter runner does not use this file; it starts the same two nodes through
flutter_components.py so it can supervise them individually.
"""
from launch import LaunchDescription
from launch.actions import DeclareLaunchArgument
from launch.substitutions import LaunchConfiguration
from launch_ros.actions import Node
from launch_ros.parameter_descriptions import ParameterValue


def generate_launch_description():
    arguments = {
        'use_sim_time': 'true',
        'person_exclusion_enabled': 'true',
        'person_x': '3.94423',
        'person_y': '-1.08',
        'person_min_distance': '1.0',
        'controller_enabled': 'false',
    }
    declared = [DeclareLaunchArgument(name, default_value=value)
                for name, value in arguments.items()]

    def value(name, kind):
        return ParameterValue(LaunchConfiguration(name), value_type=kind)

    shared = {
        'use_sim_time': value('use_sim_time', bool),
        'person_exclusion_enabled': value('person_exclusion_enabled', bool),
        'person_x': value('person_x', float),
        'person_y': value('person_y', float),
        'person_min_distance': value('person_min_distance', float),
    }
    planner = Node(
        package='custom_navigation', executable='planner_node', name='planner_node',
        output='screen', parameters=[shared],
    )
    controller = Node(
        package='custom_navigation', executable='tb3_mpc_controller',
        name='tb3_mpc_controller', output='screen',
        parameters=[dict(shared, enabled=value('controller_enabled', bool))],
        remappings=[('/plan', '/smooth_path')],
    )
    return LaunchDescription(declared + [planner, controller])
